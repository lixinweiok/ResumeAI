"""大模型调用：OpenAI 兼容协议 + 无 Key 时可用的样例模式。

只要没配置 LLM_API_KEY（或显式 LLM_MOCK=1），就返回内置样例，
让 iOS 端在没有密钥的情况下也能把整条链路走通。
"""
from __future__ import annotations

import json
import logging
import re
from typing import Any

import httpx

from .config import settings
from . import mock_data

log = logging.getLogger("llm")


class LLMError(RuntimeError):
    pass


class LLMTruncated(LLMError):
    """输出撞到 max_tokens 被硬截断。

    单独一个类型，是因为它属于**确定性失败** —— 同样的输入重试多少次都会
    在同一处被砍断，重试只是让用户白等（实测每次 25 秒起）。
    """


# 字符串内部的裸控制字符 → 合法转义写法。
# 键是真实的控制字符（如换行符本身），值是它在 JSON 里该有的样子（反斜杠 + n）。
_CTRL_ESCAPES = {"\n": "\\n", "\r": "\\r", "\t": "\\t"}


def _repair_json(s: str) -> str:
    """修复两类模型常犯、但 json 不接受的字符问题。

    ① 字符串里的**裸控制字符**（换行/制表等）—— 模型直接换了行而没写 \\n，
       报错就是 `Invalid control character at ...`。注意只能改字符串**内部**的，
       字符串外面的换行是合法缩进，改了反而破坏结构。
    ② 尾随逗号（`{"a":1,}`）—— 模型收尾时容易多写一个逗号。
    """
    out: list[str] = []
    in_str = False
    esc = False
    for ch in s:
        if not in_str:
            out.append(ch)
            if ch == '"':
                in_str = True
            continue
        if esc:                       # 上一个字符是反斜杠，这个原样保留
            out.append(ch)
            esc = False
            continue
        if ch == "\\":
            out.append(ch)
            esc = True
        elif ch == '"':
            out.append(ch)
            in_str = False
        elif ch in _CTRL_ESCAPES:
            out.append(_CTRL_ESCAPES[ch])
        elif ord(ch) < 0x20:
            out.append("\\u%04x" % ord(ch))
        else:
            out.append(ch)
    repaired = "".join(out)
    return re.sub(r",\s*([}\]])", r"\1", repaired)


def _salvage_pages(s: str) -> dict[str, Any] | None:
    """从**被截断**的 JSON 里，抢救出所有已经写完的 page 对象。

    为什么值得做：一次失败就把整批素材丢掉太浪费 —— 截断只发生在末尾，
    前面的页面其实都是完整可用的。这里按花括号配对逐个取出完整对象，
    拿回多少算多少，比整个 502 好得多。
    """
    idx = s.find('"pages"')
    if idx == -1:
        return None
    arr = s.find("[", idx)
    if arr == -1:
        return None

    objs: list[dict] = []
    i = arr + 1
    while i < len(s):
        start = s.find("{", i)
        if start == -1:
            break
        depth = 0
        in_str = False
        esc = False
        end = -1
        for k in range(start, len(s)):
            ch = s[k]
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
            elif ch == '"':
                in_str = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    end = k
                    break
        if end == -1:          # 这个对象还没写完（就是被截断的那个）
            break
        try:
            obj = json.loads(s[start : end + 1])
            if isinstance(obj, dict):
                objs.append(obj)
        except json.JSONDecodeError:
            pass               # 单个对象坏了就跳过，不影响后面
        i = end + 1

    return {"pages": objs, "skipped": []} if objs else None


def _extract_json(raw: str) -> dict[str, Any]:
    """模型偶尔会包 ```json 或前后带废话，这里做健壮解析。"""
    s = raw.strip()
    fence = re.search(r"```(?:json)?\s*(.+?)```", s, re.S)
    if fence:
        s = fence.group(1).strip()

    candidates = [s]
    start = s.find("{")
    end = s.rfind("}")
    if start != -1 and end > start:
        candidates.append(s[start : end + 1])

    last_err: json.JSONDecodeError | None = None
    for cand in candidates:
        for attempt in (cand, _repair_json(cand)):
            try:
                obj = json.loads(attempt)
            except json.JSONDecodeError as e:
                last_err = e
                continue
            if isinstance(obj, dict):
                return obj

    salvaged = _salvage_pages(s)
    if salvaged:
        log.warning(
            "JSON 不完整（%s），已从截断内容里抢救出 %d 个页面",
            last_err, len(salvaged["pages"]),
        )
        return salvaged

    raise LLMError(f"模型返回的不是合法 JSON：{last_err}")


async def complete_json(
    system: str,
    user: str,
    *,
    task: str,
    model: str | None = None,
    temperature: float = 0.3,
    max_retries: int = 2,
    ctx: dict[str, Any] | None = None,
    max_tokens: int | None = None,
) -> dict[str, Any]:
    """让模型返回 JSON。task / ctx 仅用于样例模式和日志。"""
    if settings.mock:
        log.info("[mock] %s", task)
        return mock_data.for_task(task, user, ctx)

    if not settings.llm_api_key:
        raise LLMError("未配置 LLM_API_KEY")

    payload = {
        "model": model or settings.llm_model,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "temperature": temperature,
        "response_format": {"type": "json_object"},
    }
    if max_tokens:
        payload["max_tokens"] = max_tokens
    headers = {
        "Authorization": f"Bearer {settings.llm_api_key}",
        "Content-Type": "application/json",
    }
    url = f"{settings.llm_base_url}/chat/completions"

    last_err: Exception | None = None
    async with httpx.AsyncClient(timeout=settings.request_timeout) as client:
        for attempt in range(max_retries + 1):
            try:
                r = await client.post(url, json=payload, headers=headers)
                if r.status_code == 400 and "response_format" in r.text:
                    # 有些兼容端不支持 json_object，退化成纯 prompt 约束
                    payload.pop("response_format", None)
                    r = await client.post(url, json=payload, headers=headers)
                r.raise_for_status()
                data = r.json()
                choice = data["choices"][0]
                content = choice["message"]["content"]
                # ⚠️ 先看 finish_reason：= "length" 说明输出是被 max_tokens 硬砍断的，
                # 属于**确定性失败** —— 同样的输入重试只会在同一处再砍一次，
                # 除了让用户多等 25 秒没有任何意义（线上实测白等了 78 秒）。
                if choice.get("finish_reason") == "length":
                    raise LLMTruncated(
                        f"模型输出达到 max_tokens={payload.get('max_tokens')} 被截断，"
                        "这批素材太多，请减少单批素材数量"
                    )
                return _extract_json(content)
            except LLMTruncated:
                raise                                  # 确定性失败：直接上报，不重试
            except Exception as e:  # noqa: BLE001
                last_err = e
                log.warning("LLM 调用失败（第 %d 次）：%s", attempt + 1, e)
    raise LLMError(f"LLM 调用失败：{last_err}")
