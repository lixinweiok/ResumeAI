"""AI 简历生成 · 薄后端

职责边界（保持"薄"）：
  - 保护大模型 API Key，不让它进客户端
  - 三件事：素材 → 经历原子、经历原子 + JD → 简历、AI 访谈官
  - 反幻觉校验与 ATS 打分放在服务端做（确定性、可复现）

不负责：用户体系、数据库、ima 调用（ima 由 iOS 端用用户自己的 Key 直连）。
"""
from __future__ import annotations

import logging

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import settings
from .routes import router

logging.basicConfig(
    level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s"
)

app = FastAPI(
    title="AI 简历生成 · 后端",
    version="0.1.0",
    description="薄后端：只做 LLM 代理 + 抽取 + 生成 + 反幻觉校验。",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(router, prefix="/api")


@app.get("/")
async def root() -> dict:
    return {
        "service": "ai-resume-backend",
        "docs": "/docs",
        "mock": settings.mock,
        "model": settings.llm_model,
    }


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("app.main:app", host="0.0.0.0", port=settings.port, reload=True)
