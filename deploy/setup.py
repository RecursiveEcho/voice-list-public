"""Create a private login for one deployment or validate a native build's origin."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import secrets

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--client-origin", action="store_true", help="只检查和输出客户端服务地址")
    args = parser.parse_args()
    origin = os.environ.get("ORIGIN", "").rstrip("/")
    if not re.fullmatch(r"https://[a-zA-Z0-9.-]+", origin):
        parser.error("请将 ORIGIN 设置成 HTTPS 域名，例如 https://todo.example.com，不带路径或端口")
    if args.client_origin:
        print(origin)
        return

    os.umask(0o077)
    env = ROOT / ".env"
    link = ROOT / "data/owner-link.txt"
    if env.exists() or link.exists() or (ROOT / "data/tasks.sqlite3").exists():
        parser.error("检测到已有实例，已停止。请保留原 .env 和 data 目录，不要重新初始化。")
    for name in ("data/codex", "sandbox", "models"):
        (ROOT / name).mkdir(parents=True, exist_ok=True)
    token = secrets.token_urlsafe(32)
    digest = hashlib.sha256(token.encode()).hexdigest()
    with env.open("x") as f:
        f.write(f"ORIGIN={origin}\nOWNER_HASH={digest}\nSESSION_SECRET={secrets.token_hex(32)}\n")
    with link.open("x") as f:
        f.write(f"{origin}/voice-list/#pair={token}\n")
    print("初始化完成。请私下打开 data/owner-link.txt 中的登录链接，不要分享或提交它。")


if __name__ == "__main__":
    main()
