import asyncio
import json
import os
import signal
import subprocess
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

import numpy as np
import sherpa_onnx

ROOT = Path(__file__).resolve().parent
ZONE = ZoneInfo("Asia/Shanghai")


class Recorder:
    def __init__(self):
        self.asr = sherpa_onnx.OfflineRecognizer.from_sense_voice(
            model=str(ROOT / "models/model.int8.onnx"), tokens=str(ROOT / "models/tokens.txt"),
            language="zh", use_itn=True, num_threads=2,
        )

    def transcribe(self, audio):
        raw = subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "pipe",
            "-i", "pipe:0", "-vn", "-t", "92", "-ac", "1", "-ar", "16000",
            "-f", "f32le", "pipe:1",
        ], input=audio, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, timeout=18).stdout
        samples = np.frombuffer(raw, dtype=np.float32)
        if len(samples) < 3200 or np.max(np.abs(samples)) < .001:
            return ""
        # 长语音在停顿处断开，避免截断一句话。
        parts = []
        while len(samples):
            end = len(samples)
            if end > 25 * 16000:
                frames = samples[17 * 16000:25 * 16000].reshape(-1, 1600)
                end = 17 * 16000 + int(np.argmin(np.mean(frames ** 2, axis=1))) * 1600 + 800
            stream = self.asr.create_stream()
            stream.accept_waveform(16000, samples[:end])
            self.asr.decode_stream(stream)
            parts.append(stream.result.text.strip())
            samples = samples[end:]
        return "".join(parts)


async def extract(text):
    now = datetime.now(ZONE)
    payload = {"now": now.isoformat(timespec="minutes"), "weekday": "周" + "一二三四五六日"[now.weekday()], "text": text}
    model = os.environ.get("CODEX_MODEL")
    proc = await asyncio.create_subprocess_exec(
        "codex", "exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only",
        "--disable", "shell_tool", "--disable", "unified_exec", "--disable", "multi_agent",
        "--disable", "shell_snapshot", "--disable", "in_app_local_automation",
        "-c", 'web_search="disabled"', "-c", 'model_reasoning_effort="low"',
        "-c", 'history.persistence="none"', "-c", "project_doc_max_bytes=0",
        "-c", f'model_instructions_file="{ROOT / "extract.txt"}"',
        *(["-m", model] if model else []), "--output-schema", str(ROOT / "tasks.schema.json"), "-",
        env={k:v for k,v in os.environ.items() if k not in {"OWNER_HASH","SESSION_SECRET"}},
        cwd=ROOT / "sandbox", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE, start_new_session=True,
    )
    try:
        stdout, stderr = await asyncio.wait_for(proc.communicate(json.dumps(payload, ensure_ascii=False).encode()), 65)
    except (TimeoutError, asyncio.CancelledError):
        os.killpg(proc.pid, signal.SIGKILL)
        await proc.wait()
        raise
    if proc.returncode:
        raise RuntimeError(f"模型调用失败，退出码 {proc.returncode}")
    return json.loads(stdout)["tasks"]
