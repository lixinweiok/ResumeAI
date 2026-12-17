"""运行配置：全部从环境变量 / .env 读取。"""
from __future__ import annotations

import os
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent


def _load_dotenv(path: Path) -> None:
    """.env 加载器。有 python-dotenv 就用它，没有就用内置的极简实现。"""
    if not path.exists():
        return
    try:
        from dotenv import load_dotenv  # type: ignore

        load_dotenv(path)
        return
    except ImportError:
        pass
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k, v = k.strip(), v.strip().strip('"').strip("'")
        os.environ.setdefault(k, v)


_load_dotenv(BASE_DIR / ".env")


def _bool(name: str, default: bool = False) -> bool:
    return os.getenv(name, str(int(default))).strip().lower() in {"1", "true", "yes", "on"}


class Settings:
    llm_base_url: str = os.getenv("LLM_BASE_URL", "https://api.deepseek.com/v1").rstrip("/")
    llm_api_key: str = os.getenv("LLM_API_KEY", "").strip()
    llm_model: str = os.getenv("LLM_MODEL", "deepseek-chat").strip()
    llm_model_extract: str = os.getenv("LLM_MODEL_EXTRACT", "").strip() or llm_model
    port: int = int(os.getenv("PORT", "8787"))

    # 没配 key，或显式打开，就走样例数据 —— 保证 App 在没有密钥时也能完整跑通
    mock: bool = _bool("LLM_MOCK") or not bool(os.getenv("LLM_API_KEY", "").strip())

    request_timeout: float = float(os.getenv("LLM_TIMEOUT", "120"))


settings = Settings()
