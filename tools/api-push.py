#!/usr/bin/env python3
"""
api-push.py — 在 github.com:443 被阻断、但 api.github.com 可达时推送提交。

背景
----
某些网络环境下 github.com:443 的 TCP 连接会被重置或超时，
`git push` 因此完全不可用，但 api.github.com 是通的。

本脚本用 GitHub Git Data API 复现 push 的效果：
    1. 逐个上传 blob        POST /repos/{o}/{r}/git/blobs
    2. 创建 tree            POST /repos/{o}/{r}/git/trees
    3. 创建 commit          POST /repos/{o}/{r}/git/commits
    4. 移动分支引用         POST|PATCH /repos/{o}/{r}/git/refs

关键设计：commit 的 author / committer / 时间戳全部沿用本地提交对象，
因此**远端算出的 commit SHA 与本地完全一致** —— 不会产生分叉，
本地无需 rebase，也不需要能连上 github.com 才能保持一致。

前置条件
--------
* 已在本地正常 `git commit`（本脚本推送 HEAD，不代替 commit）
* 环境变量 GH_TOKEN 提供一个有 `repo` 权限的 token
* 首次推送到**全新的空仓库**时，Git Data API 会返回
  409 "Git Repository is empty."。先用 Contents API 建一个占位文件
  初始化默认分支，之后本脚本的 force 更新会把占位提交变成孤儿。

用法
----
    export GH_TOKEN=...            # 不要写进任何文件
    python tools/api-push.py <owner> <repo> [本地仓库路径] [分支]

    # 例
    python tools/api-push.py Haohaha-11 codex-debug . main

注意
----
第 4 步用 force 更新引用，语义等同 `git push --force`。
本脚本面向单人维护的档案仓库；多人协作请勿直接套用。
"""

import base64
import datetime
import json
import os
import subprocess
import sys
import tempfile
import time

API = "https://api.github.com"
RETRIES = 5          # 该网络下 TLS 连接常被中途掐断，重试是必需的


def die(msg):
    print("错误: " + msg, file=sys.stderr)
    sys.exit(1)


def main():
    if len(sys.argv) < 3:
        die("用法: api-push.py <owner> <repo> [仓库路径] [分支]")
    owner, repo = sys.argv[1], sys.argv[2]
    repo_dir = sys.argv[3] if len(sys.argv) > 3 else "."
    branch = sys.argv[4] if len(sys.argv) > 4 else "main"

    token = os.environ.get("GH_TOKEN")
    if not token:
        die("未设置环境变量 GH_TOKEN")

    def git(*a):
        p = subprocess.run(["git", "-C", repo_dir, *a], capture_output=True)
        if p.returncode:
            die("git %s 失败: %s" % (" ".join(a), p.stderr.decode(errors="replace").strip()))
        return p.stdout

    def api(method, path, payload=None):
        """
        走 curl 而不是 urllib。

        在本仓库首次提交所处的网络里，Python 的 urllib 对 api.github.com 会随机
        抛 RemoteDisconnected / URLError（TLS 连接被中途掐断），而同一时刻 curl
        对同一个 URL 稳定返回 200。与其调 urllib 的连接参数，不如直接用 curl。
        """
        tmp = os.path.join(tempfile.gettempdir(), "ghapi_%d.json" % os.getpid())
        cmd = ["curl", "-sS", "--max-time", "120", "-o", tmp,
               "-w", "%{http_code}", "-X", method, API + path,
               "-H", "Authorization: Bearer " + token,
               "-H", "Accept: application/vnd.github+json",
               "-H", "X-GitHub-Api-Version: 2022-11-28",
               "-H", "Content-Type: application/json"]
        body_file = None
        if payload is not None:
            body_file = os.path.join(tempfile.gettempdir(), "ghbody_%d.json" % os.getpid())
            with open(body_file, "w", encoding="utf-8") as fh:
                json.dump(payload, fh)
            cmd += ["--data-binary", "@" + body_file]

        last = None
        for attempt in range(1, RETRIES + 1):
            p = subprocess.run(cmd, capture_output=True)
            code = p.stdout.decode(errors="replace").strip()[-3:]
            try:
                with open(tmp, encoding="utf-8") as fh:
                    text = fh.read()
            except OSError:
                text = ""
            if code.isdigit() and 200 <= int(code) < 300:
                for f in (tmp, body_file):
                    if f and os.path.exists(f):
                        os.remove(f)
                return json.loads(text) if text.strip() else {}
            last = "HTTP %s %s %s\n%s" % (code or "(no response)", method, path, text[:500])
            if code.isdigit() and 400 <= int(code) < 500:
                raise RuntimeError(last)          # 客户端错误，重试没意义
            if attempt < RETRIES:
                time.sleep(2 ** (attempt - 1))
        raise RuntimeError("%s %s 重试 %d 次后仍失败: %s" % (method, path, RETRIES, last))

    # ---- 远端当前的 HEAD，作为新提交的 parent ----
    try:
        remote_head = api("GET", "/repos/%s/%s/git/ref/heads/%s" % (owner, repo, branch))["object"]["sha"]
    except RuntimeError:
        remote_head = None
    print("远端 %s : %s" % (branch, remote_head or "(不存在)"))

    # ---- 1. 枚举本地 HEAD 提交的全部文件 ----
    entries = []
    for line in git("ls-tree", "-r", "HEAD", "-z").decode().split("\0"):
        if not line:
            continue
        meta, path = line.split("\t", 1)
        mode, _otype, sha = meta.split()
        entries.append({"path": path, "mode": mode, "sha": sha})
    print("文件数   : %d" % len(entries))

    # ---- 2. 上传 blob（SHA 相同即已存在，GitHub 会幂等返回）----
    for i, e in enumerate(entries, 1):
        raw = git("cat-file", "blob", e["sha"])
        r = api("POST", "/repos/%s/%s/git/blobs" % (owner, repo),
                {"content": base64.b64encode(raw).decode(), "encoding": "base64"})
        if r["sha"] != e["sha"]:
            die("blob SHA 不一致: %s 本地 %s 远端 %s" % (e["path"], e["sha"], r["sha"]))
        print("  [%2d/%d] %s" % (i, len(entries), e["path"]))

    # ---- 3. 创建 tree ----
    tree = api("POST", "/repos/%s/%s/git/trees" % (owner, repo),
               {"tree": [{"path": e["path"], "mode": e["mode"], "type": "blob", "sha": e["sha"]}
                         for e in entries]})
    local_tree = git("rev-parse", "HEAD^{tree}").decode().strip()
    if tree["sha"] != local_tree:
        die("tree SHA 不一致: 本地 %s 远端 %s" % (local_tree, tree["sha"]))
    print("tree     : %s  MATCH" % tree["sha"])

    # ---- 4. 创建 commit，沿用本地的 author/committer/时间戳与 parents ----
    raw_commit = git("cat-file", "commit", "HEAD").decode("utf-8")
    header, _, message = raw_commit.partition("\n\n")
    who = {}
    for ln in header.splitlines():
        if not ln.startswith(("author ", "committer ")):
            continue
        kind, rest = ln.split(" ", 1)
        name_email, ts, tz = rest.rsplit(" ", 2)
        name, email = name_email.rsplit(" <", 1)
        sign, hh, mm = tz[0], tz[1:3], tz[3:5]
        delta = datetime.timedelta(hours=int(hh), minutes=int(mm))
        off = datetime.timezone(-delta if sign == "-" else delta)
        who[kind] = {
            "name": name,
            "email": email.rstrip(">"),
            # ISO 8601，保持原偏移量，SHA 才能可复现
            "date": datetime.datetime.fromtimestamp(int(ts), off).strftime("%Y-%m-%dT%H:%M:%S")
                    + "%s%s:%s" % (sign, hh, mm),
        }

    parents = [p for p in git("rev-parse", "HEAD^@").decode().split()]
    commit = api("POST", "/repos/%s/%s/git/commits" % (owner, repo),
                 {"message": message, "tree": tree["sha"], "parents": parents,
                  "author": who["author"], "committer": who["committer"]})
    local_commit = git("rev-parse", "HEAD").decode().strip()
    status = "MATCH" if commit["sha"] == local_commit else "DIFFERS(本地 %s)" % local_commit
    print("commit   : %s  %s" % (commit["sha"], status))

    # ---- 5. 移动引用 ----
    if remote_head is None:
        api("POST", "/repos/%s/%s/git/refs" % (owner, repo),
            {"ref": "refs/heads/%s" % branch, "sha": commit["sha"]})
        print("ref      : 已创建 refs/heads/%s" % branch)
    else:
        api("PATCH", "/repos/%s/%s/git/refs/heads/%s" % (owner, repo, branch),
            {"sha": commit["sha"], "force": True})
        print("ref      : 已更新 refs/heads/%s" % branch)

    # ---- 6. 同步本地的远端跟踪引用（无需连通 github.com）----
    if commit["sha"] == local_commit:
        git("update-ref", "refs/remotes/origin/%s" % branch, commit["sha"])
        print("本地      : refs/remotes/origin/%s 已同步，无分叉" % branch)

    print("\n完成 -> https://github.com/%s/%s" % (owner, repo))


if __name__ == "__main__":
    main()
