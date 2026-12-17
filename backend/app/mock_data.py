"""样例模式数据。

没配 LLM_API_KEY 时启用。为了让演示"看得出是用户自己的内容"，
抽取会从真实输入里按启发式规则挑句子，而不是返回写死的假数据。
换成真 Key 后这份文件完全不参与。
"""
from __future__ import annotations

import re
from typing import Any

SENT_SPLIT = re.compile(r"[。！？\n；]")
STRONG = ("主导", "负责", "搭建", "重构", "优化", "提升", "增长", "推动", "落地", "完成", "设计", "上线")

# 「X 由 A 提升至 B」／「X 从 A 提到 B」
METRIC_RANGE = re.compile(
    r"([\u4e00-\u9fa5A-Za-z]{2,10}?)\s*(?:由|从)\s*(\d+(?:\.\d+)?%?[万亿]?)"
    r"\s*[^0-9]{0,4}?\s*(?:至|到|为)\s*(\d+(?:\.\d+)?%?[万亿]?)"
)
# 「X 突破/达到 B」
METRIC_SINGLE = re.compile(r"([\u4e00-\u9fa5A-Za-z]{2,10}?)\s*(?:突破|达到|超过)\s*(\d+(?:\.\d+)?%?[万亿]?)")

SKILL_DICT = [
    "SQL", "A/B 测试", "AB测试", "数据分析", "用户研究", "用户访谈", "漏斗分析",
    "增长策略", "用户运营", "活动策划", "项目管理", "产品设计", "推荐策略",
    "Python", "Excel", "Tableau", "埋点", "竞品分析", "需求分析", "原型设计",
    "会员体系", "私域运营", "内容运营", "商业化",
]

NAME_NOISE = re.compile(r"^[\d\s年月日到至为的了、,，.]+")


def _clean_name(s: str) -> str:
    s = NAME_NOISE.sub("", s.strip())
    s = re.sub(r"(突破|达到|超过|由|从)$", "", s)
    return s[-8:]


def _fmt_period(start: str | None, end: str | None) -> str:
    if start and end:
        return f"{start} - {end}"
    if start:
        return f"{start} - 至今"
    if end:
        return f"至 {end}"
    return ""


def _clean_title(s: str) -> str:
    s = NAME_NOISE.sub("", s.strip())
    s = re.sub(r"^(我|我们|本人)", "", s)
    head = re.split(r"[，,。；;]", s)[0]
    head = re.sub(r"^(主导了?|负责了?|做了|完成了)", "", head)
    return (head or s)[:18]


def _extract_metrics(sentence: str) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for m in METRIC_RANGE.finditer(sentence):
        name, before, after = _clean_name(m.group(1)), m.group(2), m.group(3)
        if name and before != after:
            out.append({"name": name, "before": before, "after": after})
    for m in METRIC_SINGLE.finditer(sentence):
        name, val = _clean_name(m.group(1)), m.group(2)
        if name and not any(x["name"] == name for x in out):
            out.append({"name": name, "before": None, "after": val})
    return out[:3]


def _extract_skills(sentence: str) -> list[str]:
    return [k for k in SKILL_DICT if k in sentence]


def _mock_extract(user: str, limit: int = 6) -> dict[str, Any]:
    m = re.search(r"正文开始 -+\n(.*?)\n-+ 正文结束", user, re.S)
    body = m.group(1) if m else user

    atoms: list[dict] = []
    seen: set[str] = set()
    for raw in SENT_SPLIT.split(body):
        s = raw.strip()
        if len(s) < 8:
            continue
        metrics = _extract_metrics(s)
        if not metrics and not any(k in s for k in STRONG):
            continue
        title = _clean_title(s)
        if not title or title in seen:
            continue
        seen.add(title)
        atoms.append({
            "type": "achievement" if metrics else "project",
            "title": title,
            "org": None,
            "role": None,
            "period_start": None,
            "period_end": None,
            "summary": s[:200],
            "metrics": metrics,
            "skills": _extract_skills(s),
            "evidence": [{"quote": s[:300], "locator": "样例模式自动识别"}],
            "confidence": 0.8 if metrics else 0.62,
        })
        if len(atoms) >= limit:
            break
    return {"atoms": atoms}


def _mock_generate(ctx: dict[str, Any]) -> dict[str, Any]:
    """用请求里真实的经历原子拼一份简历，保证 atom_id 能对上、溯源可点。"""
    atoms: list[dict] = ctx.get("atoms") or []
    jd: str = ctx.get("jd") or ""
    title: str = ctx.get("target_title") or ""

    pool = ["增长", "留存", "复购", "SQL", "A/B 测试", "数据分析", "漏斗分析",
            "会员体系", "用户研究", "推荐策略", "项目管理"]
    kws = [k for k in pool if k in jd or k in title] or ["沟通", "协作", "数据分析"]

    items = []
    all_skills: list[str] = []
    for a in atoms[:4]:
        aid = a["atom_id"]
        all_skills += a.get("skills") or []
        bullets = []
        for mt in (a.get("metrics") or [])[:2]:
            name = mt.get("name") or "指标"
            before, after = mt.get("before"), mt.get("after")
            if before and after:
                text = f"{name}由 {before} 提升至 {after}"
            elif after:
                text = f"{name}达到 {after}"
            else:
                continue
            bullets.append({"text": text, "citations": [aid], "judge_score": 0.88})
        if not bullets:
            summary = (a.get("summary") or "").strip()
            if summary:
                # 去掉开头的"2023年4月到2024年11月，"这类时间前缀，更像简历措辞
                clean = re.sub(r"^[\d年月日到至\-—~、,\s]+(?:到|至|~|-)?[\d年月日到至\-—~、,\s]*[，,、]?\s*", "", summary)
                if len(clean) < 6:
                    clean = summary
                bullets.append({
                    "text": clean[:60] + ("…" if len(clean) > 60 else ""),
                    "citations": [aid],
                    "judge_score": 0.7,
                })
        if not bullets:
            continue
        items.append({
            "atom_id": aid,
            "title": a.get("title"),
            "org": a.get("org"),
            "role": a.get("role"),
            "period": _fmt_period(a.get("period_start"), a.get("period_end")),
            "bullets": bullets,
        })

    sections: list[dict] = []
    if items:
        sections.append({"name": "工作经历", "items": items})

    return {
        "target_title": title or "目标岗位",
        "keywords": kws,
        "sections": sections,
        "dropped": [],
    }


def for_task(task: str, user: str, ctx: dict[str, Any] | None = None) -> dict[str, Any]:
    ctx = ctx or {}

    if task == "extract":
        return _mock_extract(user)

    if task == "to_wiki":
        return {"pages": [], "skipped": ["（样例模式：未接入大模型）"]}

    if task == "agent":
        # 样例模式下**什么都不改** —— 让用户一眼看出「现在没接大模型」，
        # 而不是假装执行成功、白高兴一场
        return {"reply": "（样例模式：还没接入大模型，所以我没法真的改简历）", "actions": []}

    if task == "suggest_target":
        return {"suggestions": [{
            "title": "增长产品经理", "company": "",
            "reason": "（样例模式示例）有会员体系重构与复购率提升的量化成果",
        }]}

    if task == "generate":
        return _mock_generate(ctx)

    if task == "interview_answer":
        best = max((s.strip() for s in SENT_SPLIT.split(user)), key=len, default="")
        if len(best) < 6:
            return {"atoms": []}
        metrics = _extract_metrics(best)
        return {
            "atoms": [{
                "type": "achievement" if metrics else "project",
                "title": _clean_title(best) or best[:18],
                "org": None, "role": None,
                "period_start": None, "period_end": None,
                "summary": best[:200],
                "metrics": metrics,
                "skills": _extract_skills(best),
                "evidence": [{"quote": best[:300], "locator": "访谈回答"}],
                "confidence": 0.8 if metrics else 0.6,
            }]
        }

    pool = [
        ("你最近三个月经手的事情里，哪一件最花心思？当时具体在解决什么问题？",
         "先锁定一件具体的近期事项，后面才好往下挖细节", "缺少近期的具体项目"),
        ("这件事最后做成了什么效果？有没有一个能拿出来的数字，比如涨了多少、省了多少时间？",
         "简历里最有说服力的就是数字", "缺少可量化的结果"),
        ("这件事里有没有哪一步是你力排众议推下去的？你当时是怎么说服别人的？",
         "体现影响力和推动力", "缺少体现主动性的细节"),
        ("你在里面具体负责哪一块？团队一共几个人，你自己动手做了什么？",
         "区分个人贡献和团队成果，避免简历注水", "个人贡献边界不清"),
        ("这件事之后有没有沉淀成可复用的方法、规范或工具？",
         "体现复用与沉淀能力", "缺少方法论沉淀"),
        ("如果重来一次，你会怎么改？",
         "挖出反思深度和优化意识", "缺少反思与迭代"),
    ]
    n = ctx.get("asked_count", 0) or 0
    if n >= len(pool):
        return {"question": "", "why": "素材已经够了，我们去看简历吧", "gap": "", "done": True}
    q, why, gap = pool[n]
    return {"question": q, "why": why, "gap": gap, "done": False}
