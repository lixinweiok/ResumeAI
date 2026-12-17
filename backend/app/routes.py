"""三个核心接口：抽取 / 生成 / AI 访谈官。"""
from __future__ import annotations

import json
import logging
import re
import uuid

from fastapi import APIRouter, File, Form, HTTPException, UploadFile

from . import prompts  # noqa: F401
from .config import settings
from .llm import LLMError, complete_json
from .schemas import (
    AgentAction,
    AgentRequest,
    AgentResponse,
    AskRequest,
    AskResponse,
    Bullet,
    ExistingPage,
    SuggestTargetRequest,
    SuggestTargetResponse,
    SuggestedTarget,
    ToWikiRequest,
    ToWikiResponse,
    WikiPageDraft,
    Evidence,
    ExperienceAtom,
    ExtractRequest,
    ExtractResponse,
    GenerateRequest,
    GenerateResponse,
    HealthResponse,
    InterviewAnswerRequest,
    InterviewNextRequest,
    InterviewQuestion,
    PersonProfile,
    PolishRequest,
    PolishResponse,
    SummarizePage,
    SummarizeRequest,
    SummarizeResponse,
    ResumeItem,
    ResumeSection,
    SourceDoc,
)

log = logging.getLogger("routes")
router = APIRouter()

CHUNK_SIZE = 6000
CHUNK_OVERLAP = 300
NUM_RE = re.compile(r"\d+(?:\.\d+)?")

# /api/to-wiki 单次请求的素材总字数上限（见下方 to_wiki 里的说明）。
# 客户端按「8 份 / 4 万字」切批，正常远到不了这里。
MAX_TOWIKI_CHARS = 80_000

# 送给模型的「经历原子」清单字数上限。
# 超过就按重要程度从低到高丢 —— 静默处理、不报错，
# 用户不需要知道「你的知识库页面太多了」。
MAX_ATOMS_CHARS = 90_000


# --------------------------------------------------------------------------
# 工具
# --------------------------------------------------------------------------
def _new_id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex[:12]}"


def _chunks(text: str) -> list[tuple[str, int]]:
    """把长文本切块，返回 (文本, 起始段号)。"""
    if len(text) <= CHUNK_SIZE:
        return [(text, 1)]
    out: list[tuple[str, int]] = []
    i = 0
    para = 1
    while i < len(text):
        piece = text[i : i + CHUNK_SIZE]
        out.append((piece, para))
        para += piece.count("\n")
        i += CHUNK_SIZE - CHUNK_OVERLAP
    return out


def _to_atoms(raw: dict, doc: SourceDoc, base_para: int) -> list[ExperienceAtom]:
    atoms: list[ExperienceAtom] = []
    for item in raw.get("atoms") or []:
        if not isinstance(item, dict) or not (item.get("title") or item.get("summary")):
            continue
        ev = []
        for e in item.get("evidence") or []:
            if not isinstance(e, dict):
                continue
            ev.append(
                Evidence(
                    source_id=doc.source_id,
                    external_id=doc.external_id,
                    quote=str(e.get("quote", ""))[:500],
                    locator=str(e.get("locator") or f"第 {base_para} 段"),
                )
            )
        # 没有出处的条目直接丢掉 —— 反幻觉第一道闸
        if not ev:
            continue
        try:
            atoms.append(
                ExperienceAtom(
                    atom_id=_new_id("atm"),
                    type=item.get("type") or "achievement",
                    title=str(item.get("title") or "")[:120],
                    org=item.get("org"),
                    role=item.get("role"),
                    period_start=item.get("period_start"),
                    period_end=item.get("period_end"),
                    summary=str(item.get("summary") or "")[:400],
                    metrics=[
                        m for m in (item.get("metrics") or []) if isinstance(m, dict)
                    ],
                    skills=[str(s) for s in (item.get("skills") or [])][:20],
                    evidence=ev,
                    status="auto_extracted",
                    confidence=float(item.get("confidence") or 0.6),
                )
            )
        except Exception as e:  # noqa: BLE001
            log.warning("跳过一条无法解析的原子：%s", e)
    return atoms


def _doc_block(doc: SourceDoc) -> str:
    head = f"【素材 source_id={doc.source_id}｜标题：{doc.title or '未命名'}】"
    return f"{head}\n{doc.text}"


# --------------------------------------------------------------------------
# 健康检查
# --------------------------------------------------------------------------
@router.get("/health", response_model=HealthResponse)
async def health() -> HealthResponse:
    return HealthResponse(
        ok=True,
        mock=settings.mock,
        model=settings.llm_model,
        llm_configured=bool(settings.llm_api_key),
    )


# --------------------------------------------------------------------------
# 0. 文档解析（ima 只给原始文件，所以解析必须在服务端做）
# --------------------------------------------------------------------------
@router.post("/parse")
async def parse_document(
    file: UploadFile = File(...),
    title: str = Form(default=""),
) -> dict:
    """接收原始文件，返回纯文本。

    ima 的 OpenAPI 只暴露原始文件下载链接，不暴露它内部解析好的内容，
    所以 App 把文件转发到这里，由服务端解析。
    """
    from . import parsers

    data = await file.read()
    if len(data) > 40 * 1024 * 1024:
        raise HTTPException(413, "文件超过 40MB，太大了")

    name = file.filename or title or "upload"
    try:
        text = parsers.extract_text(name, data, file.content_type or "")
    except ValueError as e:
        raise HTTPException(422, str(e)) from e
    except Exception as e:  # noqa: BLE001
        log.exception("解析失败：%s", name)
        raise HTTPException(500, f"解析 {name} 失败：{e}") from e

    if not text.strip():
        raise HTTPException(422, "解析出来是空的，可能是扫描件或纯图片文件")

    return {"title": title or name, "filename": name, "text": text, "chars": len(text)}


# --------------------------------------------------------------------------
# 1. 抽取
# --------------------------------------------------------------------------
@router.post("/extract", response_model=ExtractResponse)
async def extract(req: ExtractRequest) -> ExtractResponse:
    if not req.docs:
        raise HTTPException(400, "docs 不能为空")

    all_atoms: list[ExperienceAtom] = []
    for doc in req.docs:
        if not doc.text.strip():
            continue
        for piece, para in _chunks(doc.text):
            user = (
                f"素材标题：{doc.title or '未命名'}\n"
                f"素材来源 ID：{doc.source_id}\n\n"
                f"--- 正文开始 ---\n{piece}\n--- 正文结束 ---\n"
            )
            try:
                raw = await complete_json(
                    prompts.EXTRACT_SYSTEM,
                    user,
                    task="extract",
                    model=settings.llm_model_extract,
                    temperature=0.1,
                )
            except LLMError as e:
                raise HTTPException(502, f"抽取失败：{e}") from e
            all_atoms.extend(_to_atoms(raw, doc, para))

    return ExtractResponse(
        atoms=all_atoms,
        stats={"docs": len(req.docs), "atoms": len(all_atoms)},
    )


# --------------------------------------------------------------------------
# 1.5 素材 → wiki 页面（分类 + 归并 + 生成正文 + 建议双链）
# --------------------------------------------------------------------------
@router.post("/to-wiki", response_model=ToWikiResponse)
async def to_wiki(req: ToWikiRequest) -> ToWikiResponse:
    """把素材整理成 wiki 页面。

    一次 LLM 调用同时完成：分类、跨素材归并、生成 Markdown 正文、建议双向链接。
    比"先抽取再归并再生成"少两次往返，也更省 token。
    """
    if not req.sources:
        raise HTTPException(400, "sources 不能为空")

    # 为什么要拦这一刀：一次把上百份素材塞进来时，prompt 实测能到 10 万+ tokens，
    # 留给输出的上下文所剩无几 → 必然被 max_tokens 截断。与其让用户白等 3 轮重试
    # 再收到一个语焉不详的 502，不如立刻说清原因和上限。
    total_chars = sum(len(d.text) for d in req.sources)
    if total_chars > MAX_TOWIKI_CHARS:
        raise HTTPException(
            413,
            f"单次整理的素材太多（{len(req.sources)} 份 / 共 {total_chars} 字，"
            f"上限 {MAX_TOWIKI_CHARS} 字）。请分批上传。",
        )

    blocks = []
    for d in req.sources:
        blocks.append(
            f"### 素材：{d.title or '未命名'}\n"
            f"（source_id={d.source_id}）\n\n{d.text[:12000]}\n"
        )

    existing = [
        {"id": p.id, "title": p.title, "summary": p.summary[:60]}
        for p in req.existing_pages[:200]
    ]

    user = (
        "## 已有页面（合并目标只能从这里选）\n"
        + (json.dumps(existing, ensure_ascii=False, indent=1) if existing else "（知识库还是空的）")
        + "\n\n## 本次素材\n" + "\n".join(blocks)
    )

    try:
        raw = await complete_json(
            prompts.WIKI_SYSTEM, user, task="to_wiki", temperature=0.3, max_tokens=16000
        )
    except LLMError as e:
        raise HTTPException(502, f"整理失败：{e}") from e

    valid_ids = {p.id for p in req.existing_pages}
    source_titles = {d.title for d in req.sources if d.title}

    pages: list[WikiPageDraft] = []
    for item in raw.get("pages") or []:
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "").strip()
        body = str(item.get("body_markdown") or "").strip()
        if not title or not body:
            continue

        action = item.get("action") if item.get("action") in ("create", "merge") else "create"
        target = item.get("target_page_id")
        # 合并目标必须真实存在，否则降级为新建
        if action == "merge" and target not in valid_ids:
            action, target = "create", None

        # 链接清洗：去掉空串和自链接，去重
        links: list[str] = []
        for l in item.get("links") or []:
            t = str(l).strip()
            if t and t != title and t not in links:
                links.append(t)

        refs = []
        for r in item.get("source_refs") or []:
            if isinstance(r, dict) and r.get("title"):
                refs.append({"title": str(r["title"]), "locator": str(r.get("locator") or "")})
        if not refs and source_titles:
            refs = [{"title": t, "locator": ""} for t in list(source_titles)[:3]]

        pages.append(WikiPageDraft(
            action=action,
            target_page_id=target,
            title=title[:80],
            type=str(item.get("type") or "note"),
            tags=[str(t)[:20] for t in (item.get("tags") or [])][:6],
            body_markdown=body[:8000],
            links=links,
            metrics=[m for m in (item.get("metrics") or []) if isinstance(m, dict)],
            source_refs=refs,
            importance=_score_opt(item.get("importance")),
        ))

    # ⚠️ 这里以前直接 502。但访谈官问「你的电话是多少」时，
    # 回答本身够不上一个 wiki 页面，属于正常情况 —— 不该弹「出问题了」。
    # 前端拿到空数组会自己决定怎么办（访谈里是累积进「个人信息」页）。

    # 同名草稿合并 —— 模型不一定每次都听话，这里兜一道。
    # 同一个标题只保留一页，正文拼接、标签取并集、出处合并。
    merged_by_title: dict[str, WikiPageDraft] = {}
    order: list[str] = []
    for pg in pages:
        key = pg.title.strip()
        if key not in merged_by_title:
            merged_by_title[key] = pg
            order.append(key)
            continue
        base = merged_by_title[key]
        if pg.body_markdown.strip() not in base.body_markdown:
            base.body_markdown += "\n\n---\n\n" + pg.body_markdown
        base.tags = sorted(set(base.tags) | set(pg.tags))
        # 合并时取较高的那个分数 —— 合并后的页面内容只会更多、不会更次要
        if pg.importance is not None:
            base.importance = max(base.importance or 0.0, pg.importance)
        base.links = list(dict.fromkeys(base.links + pg.links))
        base.metrics = base.metrics + [m for m in pg.metrics if m not in base.metrics]
        seen = {(r.get("title"), r.get("locator")) for r in base.source_refs}
        base.source_refs += [
            r for r in pg.source_refs if (r.get("title"), r.get("locator")) not in seen
        ]
    pages = [merged_by_title[k] for k in order]

    return ToWikiResponse(
        pages=pages,
        skipped=[str(x) for x in (raw.get("skipped") or [])][:10],
        stats={
            "sources": len(req.sources),
            "pages": len(pages),
            "merged": sum(1 for p in pages if p.action == "merge"),
            "created": sum(1 for p in pages if p.action == "create"),
        },
    )


# --------------------------------------------------------------------------
# 1.8 问知识库 —— 访谈官不只是问，也要能回答
# --------------------------------------------------------------------------
@router.post("/ask", response_model=AskResponse)
async def ask(req: AskRequest) -> AskResponse:
    if not req.pages:
        return AskResponse(answer="知识库里还没有能回答这个问题的内容。", used_titles=[])

    blocks = "\n\n".join(f"### {p.title}\n{p.body[:3000]}" for p in req.pages[:8])
    user = f"用户的问题：{req.question}\n\n相关页面：\n\n{blocks}"
    try:
        raw = await complete_json(prompts.ASK_SYSTEM, user, task="ask",
                                  temperature=0.3, max_tokens=1200)
    except LLMError as e:
        raise HTTPException(502, f"回答失败：{e}") from e
    return AskResponse(
        answer=str(raw.get("answer") or "").strip(),
        used_titles=[str(t) for t in (raw.get("used_titles") or [])][:6],
    )


# --------------------------------------------------------------------------
# 2. 生成简历（含本地反幻觉 + ATS 校验）
# --------------------------------------------------------------------------
def _atom_text(a: ExperienceAtom) -> str:
    parts = [a.title, a.summary, a.role or "", a.org or ""]
    for m in a.metrics:
        parts += [m.name, m.before or "", m.after or ""]
    parts += a.skills
    parts += [e.quote for e in a.evidence]
    return " ".join(parts)


def _score(value: object, default: float = 0.5) -> float:
    """把模型给的分数收敛到 0~1。

    模型经常给 `null`、字符串、或者干脆不给 —— 一律回落到 default，
    绝不让一个分数把整份简历的生成搞挂。
    """
    try:
        f = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default
    if f != f:            # NaN
        return default
    return min(1.0, max(0.0, f))


def _score_opt(value: object) -> float | None:
    """和 `_score` 一样收敛到 0~1，但**缺失时返回 None** 而不是 0.5。

    为什么要区分：展示给用户看的分数不能用 0.5 冒充 ——
    那会让人以为「这页就是中等重要」，而模型其实压根没给分。
    """
    if value is None:
        return None
    try:
        f = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    if f != f:
        return None
    return min(1.0, max(0.0, f))


def _trim_by_budget(items: list, size_of, score_of, budget: int) -> list:
    """把列表压到字数预算内：**从分数最低的开始丢**，保留原有顺序。

    为什么要这么做：知识库里页面一多，原样塞给模型就会撑爆上下文窗口。
    与其报错让用户自己去删知识库，不如静默保留最该保留的那些。

    - `size_of(item) -> int`：这一项大概占多少字（**返回数字**，不是文本）
    - `score_of(item) -> float`：分数，越低越先被丢

    ⚠️ **只用于「已有页面清单」「经历原子」这类参考信息** ——
    用户刚上传的素材永远不在这里丢（素材分批由客户端保证）。
    """
    if not items:
        return items
    total = sum(size_of(i) for i in items)
    if total <= budget:
        return items

    kept: list = list(items)
    # 分数低的先丢；同分时保留靠前的，保证结果稳定可复现
    for idx in sorted(range(len(kept)), key=lambda i: (score_of(kept[i]), -i)):
        if total <= budget:
            break
        total -= size_of(kept[idx])
        kept[idx] = None
    out = [x for x in kept if x is not None]
    log.warning("上下文预算 %d 字：丢弃了 %d 项参考信息（按重要程度从低到高）",
                budget, len(items) - len(out))
    return out




def _normalize_for_match(s: str) -> str:
    """去掉所有空白、转小写 —— 用于「这个词是不是真在素材里出现过」的比对。
    邮箱/电话在文本里可能带空格或大小写差异。"""
    return re.sub(r"\s+", "", s).lower()


def _appears_in_materials(value: str, haystack_norm: str) -> bool:
    """这个值是不是**真的在素材里出现过**。用来挡模型凭空编的个人信息。"""
    v = _normalize_for_match(value)
    return bool(v) and v in haystack_norm


def _digits_all_present(text: str, haystack_norm: str) -> bool:
    """text 里的每个数字都要能在素材里找到（和 bullet 用的是同一套数字闸门）。"""
    return all(n in haystack_norm or n.lstrip("0") in haystack_norm
               for n in NUM_RE.findall(text))


def _check_bullet(text: str, cited: list[ExperienceAtom]) -> tuple[bool, str]:
    """反幻觉硬校验：bullet 里出现的每个数字，必须能在被引用的原子里找到。"""
    if not cited:
        return False, "没有引用任何经历原子"
    haystack = " ".join(_atom_text(a) for a in cited)
    for num in NUM_RE.findall(text):
        if num not in haystack and num.lstrip("0") not in haystack:
            return False, f"数字 {num} 在被引用的素材里找不到出处"
    return True, ""


def _ats_score(resume_text: str, keywords: list[str]) -> tuple[int, list[str]]:
    """ATS 关键词覆盖率。忽略空格与大小写差异（"A/B测试" 与 "A/B 测试" 视为同词）。"""
    if not keywords:
        return 0, []

    def norm(s: str) -> str:
        return re.sub(r"\s+", "", s).lower()

    low = norm(resume_text)
    missing = [k for k in keywords if norm(k) not in low]
    hit = len(keywords) - len(missing)
    return int(round(hit / len(keywords) * 100)), missing


async def _verify_bullets(items: list[tuple[str, str]]) -> dict[int, str]:
    """用 LLM 复核每条 bullet 是否完全被素材支撑。

    items: [(bullet 文本, 引用素材原文拼接), ...]
    返回: {index: 不通过的原因}（通过的 index 不出现）
    """
    if not items:
        return {}

    blocks = []
    for i, (text, source) in enumerate(items):
        blocks.append(
            f"[{i}]\n简历描述：{text}\n引用素材：{source[:1200]}\n"
        )
    user = "请逐条核查：\n\n" + "\n".join(blocks)

    try:
        raw = await complete_json(
            prompts.VERIFY_SYSTEM, user, task="verify", temperature=0.0
        )
    except LLMError as e:
        # ⚠️ 复核失败**绝不能放行**。
        # 原来这里是 `return {}`（= 一条问题都没有），等于「判官一出错，未经核对的内容
        # 就全进简历了」—— 这正是「乱编」能溜进来的口子。
        # 用户明确要求内容完全由知识库提供，所以宁可这一轮不生成。
        log.warning("复核调用失败，不放行：%s", e)
        raise LLMError(
            "这次没能把生成的内容和你的素材逐条核对，为避免编造，先不生成。稍后重试即可。"
        ) from e

    bad: dict[int, str] = {}
    for r in raw.get("results") or []:
        if not isinstance(r, dict):
            continue
        try:
            idx = int(r.get("index"))
        except (TypeError, ValueError):
            continue
        if r.get("ok") is False and 0 <= idx < len(items):
            bad[idx] = str(r.get("reason") or "素材里找不到依据")
    return bad


@router.post("/generate", response_model=GenerateResponse)
async def generate(req: GenerateRequest) -> GenerateResponse:
    if not req.atoms:
        raise HTTPException(400, "atoms 不能为空，请先做素材抽取或 AI 访谈")

    # 页面太多会撑爆上下文 —— 按重要程度从低到高静默截断，
    # 不报错也不打扰用户。没有分数的（老页面）按中位数对待，不会被优先丢。
    atoms_in = _trim_by_budget(
        req.atoms,
        size_of=lambda a: len(a.title) + len(a.summary) + sum(len(s) for s in a.skills) + 80,
        score_of=lambda a: a.importance if a.importance is not None else 0.5,
        budget=MAX_ATOMS_CHARS,
    )
    if not atoms_in:
        raise HTTPException(400, "没有可用的经历，请先补充素材")

    atom_map = {a.atom_id: a for a in atoms_in}
    listing = []
    for a in atoms_in:
        listing.append(
            {
                "atom_id": a.atom_id,
                "type": a.type,
                "title": a.title,
                "org": a.org,
                "role": a.role,
                "period_start": a.period_start,
                "period_end": a.period_end,
                "summary": a.summary,
                "metrics": [m.model_dump() for m in a.metrics],
                "skills": a.skills,
            }
        )

    user = (
        f"目标岗位：{req.target_title or '（未填写）'}\n"
        f"目标公司：{req.target_company or '（未填写）'}\n\n"
        f"--- 岗位 JD 开始 ---\n{req.jd or '（未提供 JD，请按标题推断通用要求）'}\n--- JD 结束 ---\n\n"
        f"--- 候选人经历原子（只能用这些）---\n"
        f"{json.dumps(listing, ensure_ascii=False, indent=1)}\n"
        f"--- 经历原子结束 ---\n"
    )

    try:
        raw = await complete_json(
            prompts.GENERATE_SYSTEM,
            user,
            task="generate",
            temperature=0.4,
            ctx={"atoms": listing, "jd": req.jd, "target_title": req.target_title},
        )
    except LLMError as e:
        raise HTTPException(502, f"生成失败：{e}") from e

    sections: list[ResumeSection] = []
    dropped: list[str] = list(raw.get("dropped") or [])   # 模型主动跳过
    blocked: list[str] = []                                # 被校验拦下

    for sec in raw.get("sections") or []:
        items: list[ResumeItem] = []
        for it in sec.get("items") or []:
            aid = it.get("atom_id") or ""
            atom = atom_map.get(aid)
            if atom is None:
                blocked.append(f"引用了不存在的 atom_id：{aid}")
                continue
            bullets: list[Bullet] = []
            for b in it.get("bullets") or []:
                if isinstance(b, str):
                    b = {"text": b}
                text = str(b.get("text") or "").strip()
                if not text:
                    continue
                cited_ids = [c for c in (b.get("citations") or []) if c in atom_map]
                if aid not in cited_ids:
                    cited_ids.append(aid)
                cited = [atom_map[c] for c in cited_ids]
                ok, reason = _check_bullet(text, cited)
                if not ok:
                    blocked.append(f"「{text[:24]}…」— {reason}")
                    continue
                bullets.append(
                    Bullet(
                        text=text,
                        citations=cited_ids,
                        source_titles=[atom_map[c].title for c in cited_ids],
                        judge_score=float(b.get("judge_score") or 0.7),
                    )
                )
            if bullets:
                period = (it.get("period") or "").strip()
                if not period:
                    if atom.period_start and atom.period_end:
                        period = f"{atom.period_start} - {atom.period_end}"
                    elif atom.period_start:
                        period = f"{atom.period_start} - 至今"
                    elif atom.period_end:
                        period = f"至 {atom.period_end}"
                items.append(
                    ResumeItem(
                        atom_id=aid,
                        title=it.get("title") or atom.title,
                        org=it.get("org") or atom.org,
                        role=it.get("role") or atom.role,
                        period=period,
                        bullets=bullets,
                        # 超页时靠这两个分决定舍弃谁 —— 模型没给就按中位数兜底
                        importance=_score(it.get("importance")),
                        relevance=_score(it.get("relevance")),
                    )
                )
        if items:
            sections.append(ResumeSection(name=sec.get("name") or "经历", items=items))

    if not sections:
        raise HTTPException(502, "生成结果里没有任何可溯源的条目，请增加素材后重试")


    # ---- 反幻觉第二道闸：LLM 复核（数字校验拦不住定性编造）----
    check_list: list[tuple[str, str]] = []
    locator: list[tuple[int, int, int]] = []   # (section, item, bullet)
    for si, sec in enumerate(sections):
        for ii, it in enumerate(sec.items):
            cited = " ".join(
                _atom_text(atom_map[c]) for c in it.bullets[0].citations if c in atom_map
            ) if it.bullets else ""
            for bi, b in enumerate(it.bullets):
                src = " ".join(
                    _atom_text(atom_map[c]) for c in b.citations if c in atom_map
                )
                check_list.append((b.text, src or cited))
                locator.append((si, ii, bi))

    try:
        bad = await _verify_bullets(check_list)
    except LLMError as e:
        # 复核没跑成 → 不放行（见 _verify_bullets 里的说明）
        raise HTTPException(502, str(e)) from e
    if bad:
        # 从后往前删，避免索引错位
        for k in sorted(bad.keys(), reverse=True):
            si, ii, bi = locator[k]
            text = sections[si].items[ii].bullets[bi].text
            blocked.append(f"「{text[:24]}…」— {bad[k]}")
            sections[si].items[ii].bullets.pop(bi)
        # 清掉没有 bullet 的条目/分区
        for sec in sections:
            sec.items = [it for it in sec.items if it.bullets]
        sections = [s for s in sections if s.items]
        if not sections:
            raise HTTPException(
                502, "生成的每条内容都没能通过素材核对，请补充更具体的素材后重试"
            )

    keywords = [str(k) for k in (raw.get("keywords") or [])][:20]
    flat = " ".join(
        b.text for s in sections for i in s.items for b in i.bullets
    ) + " ".join(a.skills and " ".join(a.skills) for a in req.atoms if a.skills)
    ats, missing = _ats_score(flat, keywords)

    # 个人信息：**用户手动填的优先**，空着的字段用模型从素材里提的补上。
    # 以前这里只用「目标岗位」兜底 headline，姓名/联系方式全空 ——
    # 用户上传了一堆材料，简历上却没有名字。
    lp = raw.get("profile") or {}

    # 素材全文（归一化后）—— 用来核对模型填的个人信息**是不是编的**。
    # 姓名/电话/邮箱/城市都是字面量，直接在素材里找就行。
    material_norm = _normalize_for_match(
        " ".join(_atom_text(a) for a in atoms_in)
        + " " + " ".join(a.title + " " + a.summary for a in atoms_in)
    )

    def pick(field: str, fallback: str = "") -> str:
        mine = (getattr(req.profile, field, "") or "").strip()
        if mine:
            return mine            # 用户自己填的，不需要核对
        model_val = lp.get(field)
        if not isinstance(model_val, str):
            return fallback
        v = model_val.strip()
        if not v:
            return fallback
        if field == "headline":
            # headline 是**概括性的话**（如「5 年增长产品经验」），不可能是素材里的原句，
            # 所以只查它里面的数字有没有出处 —— 数字编了就是硬伤。
            if not _digits_all_present(v, material_norm):
                log.warning("丢弃模型编造的 headline：%r", v)
                return fallback
            return v
        # name / email / phone / city：必须**逐字**能在素材里找到，找不到就是编的
        if not _appears_in_materials(v, material_norm):
            log.warning("丢弃模型编造的个人信息 %s=%r（素材里找不到）", field, v)
            return fallback
        return v

    profile = PersonProfile(
        name=pick("name"),
        headline=pick("headline", req.target_title or ""),
        email=pick("email"),
        phone=pick("phone"),
        city=pick("city"),
    )

    return GenerateResponse(
        resume_id=_new_id("rsm"),
        target_title=raw.get("target_title") or req.target_title,
        target_company=req.target_company,
        keywords=keywords,
        sections=sections,
        ats_score=ats,
        ats_missing=missing,
        dropped=dropped,
        blocked=blocked,
        profile=profile,
    )


# --------------------------------------------------------------------------
# 3. AI 访谈官
# --------------------------------------------------------------------------
@router.post("/interview/next", response_model=InterviewQuestion)
async def interview_next(req: InterviewNextRequest) -> InterviewQuestion:
    # 这里以前是「问满 8 轮就强制收尾」。
    # 现在**不由 AI 判断够不够** —— 什么时候结束由用户决定（点「完成」）。
    # 只留一个很宽松的安全阀，防止接口被反复调用时空转。
    if req.asked_count >= 60:
        return InterviewQuestion(
            question="", why="今天聊得够多了，先去看看知识库吧", gap="", done=True
        )

    known = [
        {"title": a.title, "summary": a.summary, "metrics": [m.name for m in a.metrics]}
        for a in req.known_atoms
    ]
    hist = "\n".join(
        f"{'访谈官' if t.role == 'ai' else '用户'}：{t.text}" for t in req.history
    ) or "（还没开始）"

    user = (
        f"目标岗位 JD：{req.jd or '（未提供）'}\n\n"
        f"已经掌握的经历（不要重复问）：\n"
        f"{json.dumps(known, ensure_ascii=False)}\n\n"
        f"对话历史：\n{hist}\n\n"
        f"这已经是第 {req.asked_count + 1} 个问题。"
    )
    try:
        raw = await complete_json(
            prompts.INTERVIEW_SYSTEM,
            user,
            task="interview_next",
            temperature=0.7,
            ctx={"asked_count": req.asked_count},
        )
    except LLMError as e:
        raise HTTPException(502, f"访谈失败：{e}") from e

    return InterviewQuestion(
        question=str(raw.get("question") or ""),
        why=str(raw.get("why") or ""),
        gap=str(raw.get("gap") or ""),
        done=bool(raw.get("done")),
    )


@router.post("/interview/answer", response_model=ExtractResponse)
async def interview_answer(req: InterviewAnswerRequest) -> ExtractResponse:
    doc = SourceDoc(
        source_id=req.source_id,
        external_id="",
        title=f"访谈回答：{req.question[:40]}",
        text=req.answer,
    )
    user = (
        f"访谈官问的问题是：{req.question}\n\n"
        f"用户的回答原文如下：\n---\n{req.answer}\n---\n"
    )
    try:
        raw = await complete_json(
            prompts.INTERVIEW_ANSWER_SYSTEM,
            user,
            task="interview_answer",
            temperature=0.2,
        )
    except LLMError as e:
        raise HTTPException(502, f"解析回答失败：{e}") from e

    atoms = _to_atoms(raw, doc, 1)
    return ExtractResponse(atoms=atoms, stats={"atoms": len(atoms)})


# --------------------------------------------------------------------------
# 4. 访谈官直接操作简历：自然语言 → 结构化动作
# --------------------------------------------------------------------------
_VALID_ACTIONS = {
    # 简历侧
    "add_item", "add_new", "delete_item", "delete_bullet", "delete_module",
    "edit_item", "edit_bullet", "edit_profile", "delete_profile", "generate",
    "list_resume", "polish_bullet",
    # 知识库（wiki 页面）侧
    "list_pages", "read_page", "create_page", "edit_page", "replace_text",
    "delete_page", "merge_pages",
}
# `body` 是 edit_page 用的：改知识库页面的正文
_VALID_FIELDS = {"title", "org", "role", "period", "body"}
_VALID_PROFILE_FIELDS = {"name", "headline", "email", "phone", "city"}
_VALID_PAGE_TYPES = {
    "experience", "project", "role", "skill", "company",
    "person", "education", "strength", "note",
}
_VALID_EDIT_PAGE_MODES = {"append", "replace"}


@router.post("/agent", response_model=AgentResponse)
async def agent(req: AgentRequest) -> AgentResponse:
    """把用户一句话解析成**可执行的动作**。

    刻意不让模型直接改数据：它只负责表达意图，落地由客户端逐步执行 ——
    这样每一步都能校验、能撤销，也不会因为模型一句幻觉把简历改坏。
    """
    if not req.utterance.strip():
        raise HTTPException(400, "utterance 不能为空")

    privacy_intent = any(k in req.utterance for k in (
        "隐私", "手机号", "电话", "邮箱", "住址", "身份证", "敏感",
    ))
    pages = []
    for p in req.pages[:300]:
        item = {"title": p.title, "summary": p.summary[:80]}
        if privacy_intent and p.body:
            item["body"] = p.body[:2000]
        pages.append(item)
    user = (
        f"## 用户说\n{req.utterance}\n\n"
        "## 当前简历\n"
        + (json.dumps(req.resume_summary, ensure_ascii=False, indent=1)
           if req.resume_summary else "（还没有简历）")
        + "\n\n## 知识库页面清单\n"
        + (json.dumps(pages, ensure_ascii=False, indent=1) if pages else "（知识库是空的）")
    )
    try:
        raw = await complete_json(prompts.AGENT_SYSTEM, user, task="agent",
                                  temperature=0.2, max_tokens=2000)
    except LLMError as e:
        raise HTTPException(502, f"理解你的意思时出错了：{e}") from e

    actions: list[AgentAction] = []
    for a in raw.get("actions") or []:
        if not isinstance(a, dict):
            continue
        t = str(a.get("type") or "")
        # 不认识的类型直接丢掉 —— 宁可少做一个动作，也不能让客户端收到没定义过的东西
        if t not in _VALID_ACTIONS:
            continue
        field = str(a.get("field") or "")
        mode = str(a.get("mode") or "")
        page_type = str(a.get("page_type") or "")
        # merge_pages 的标题列表：去重、剔除空串、封顶 12 个
        titles: list[str] = []
        for t2 in (a.get("page_titles") or []):
            t2 = str(t2).strip()[:120]
            if t2 and t2 not in titles:
                titles.append(t2)
        actions.append(AgentAction(
            type=t,
            page_title=str(a.get("page_title") or "")[:120],
            page_titles=titles[:12],
            page_type=page_type if page_type in _VALID_PAGE_TYPES else "",
            section=str(a.get("section") or "")[:20],
            item_title=str(a.get("item_title") or "")[:120],
            field=field if field in (_VALID_PROFILE_FIELDS if t == "edit_profile" else _VALID_FIELDS) else "",
            old=str(a.get("old") or "")[:200],
            new=str(a.get("new") or "")[:2000],
            mode=mode if mode in _VALID_EDIT_PAGE_MODES else "",
            query=str(a.get("query") or "")[:60],
        ))

    return AgentResponse(reply=str(raw.get("reply") or "").strip(), actions=actions)


# --------------------------------------------------------------------------
# 4b. 归纳总结：把散在几页里的内容并成一页
# --------------------------------------------------------------------------
@router.post("/summarize", response_model=SummarizeResponse)
async def summarize(req: SummarizeRequest) -> SummarizeResponse:
    """把用户指定的几页**归纳成一页**。

    这是不可逆操作的前半段（后半段是客户端删原页），所以这里只负责"合并出正文"，
    并且把**完全没用上的源页面**报回去 —— 让用户知道可能丢了东西，再决定要不要删。
    """
    if len(req.pages) < 2:
        raise HTTPException(400, "至少要有两页才能归纳")

    material = "\n\n".join(
        f"### 源页面：{pg.title}\n{pg.body}" for pg in req.pages
    )
    if len(material) > MAX_TOWIKI_CHARS:
        material = material[:MAX_TOWIKI_CHARS]

    user = (
        f"## 要归纳的源页面（共 {len(req.pages)} 页）\n{material}\n\n"
        f"## 合并后的标题要求\n{req.new_title or '（由你取一个，不超过 20 字）'}\n\n"
        "## 知识库里已有的其他页面（`links` 只能从这里挑，用来挂 [[链接]]）\n"
        + (json.dumps([p.title for p in req.existing_pages[:200]], ensure_ascii=False)
           if req.existing_pages else "（没有其他页面）")
    )
    try:
        raw = await complete_json(prompts.MERGE_SYSTEM, user, task="summarize",
                                  temperature=0.2, max_tokens=4000)
    except LLMError as e:
        raise HTTPException(502, f"归纳失败：{e}") from e

    title = str(raw.get("title") or req.new_title or req.pages[0].title).strip()[:40]
    body = str(raw.get("body_markdown") or "").strip()
    if not body:
        raise HTTPException(502, "归纳没有产出内容，原始页面未改动")

    # **数字闸门**：合并后的正文里每个数字，都必须能在源页面里找到。
    # 归纳最容易出的错就是"顺手把 18% 写成 20%"，这一步直接拦掉。
    hay = " ".join(pg.body for pg in req.pages)
    if not _digits_all_present(body, hay):
        bad = [n for n in NUM_RE.findall(body)
               if n not in hay and n.lstrip("0") not in hay]
        raise HTTPException(502, f"归纳结果里出现了源页面没有的数字 {'、'.join(sorted(set(bad))[:5])}，已放弃合并")

    source_titles = [pg.title for pg in req.pages]
    unused = [str(t) for t in (raw.get("unused_titles") or []) if str(t) in source_titles]
    links = [str(t) for t in (raw.get("links") or []) if str(t)]
    tags = [str(t)[:20] for t in (raw.get("tags") or [])][:8]

    return SummarizeResponse(title=title, body_markdown=body,
                             tags=tags, links=links, unused_titles=unused)


# --------------------------------------------------------------------------
# 4c. 润色一条简历要点（表达变，事实不变）
# --------------------------------------------------------------------------
@router.post("/polish", response_model=PolishResponse)
async def polish(req: PolishRequest) -> PolishResponse:
    """按目标岗位重写一条要点。

    和生成简历时**同一套数字闸门**：新文字里出现的每个数字，都必须能在它引用的
    素材里找到出处。过不了就原样退回，绝不落地。
    """
    bullet = req.bullet.strip()
    if not bullet:
        raise HTTPException(400, "要点不能为空")

    user = (
        f"## 目标岗位 JD\n{req.jd or '（未提供，按通用最佳实践润色）'}\n\n"
        f"## 这条要点的原文\n{bullet}\n\n"
        f"## 它引用的素材原文（**只有这里出现过的数字/成果才允许写**）\n"
        f"{req.source_text[:4000] or '（没有素材，这种情况下不要新增任何数字）'}"
    )
    try:
        raw = await complete_json(prompts.POLISH_SYSTEM, user, task="polish",
                                  temperature=0.3, max_tokens=600)
    except LLMError as e:
        raise HTTPException(502, f"润色失败：{e}") from e

    out = str(raw.get("bullet") or "").strip()
    changed = bool(raw.get("changed")) and bool(out) and out != bullet
    if not changed:
        return PolishResponse(bullet=bullet, changed=False,
                              rejected_reason=str(raw.get("rejected_reason") or "模型认为这条不用改"))

    if not _digits_all_present(out, req.source_text):
        bad = [n for n in NUM_RE.findall(out)
               if n not in req.source_text and n.lstrip("0") not in req.source_text]
        return PolishResponse(
            bullet=bullet, changed=False,
            rejected_reason=f"润色结果里出现了素材中没有的数字 {'、'.join(sorted(set(bad))[:5])}，已放弃改动")

    return PolishResponse(bullet=out, changed=True)


# --------------------------------------------------------------------------
# 5. 空白简历时：推荐值得投的岗位
# --------------------------------------------------------------------------
@router.post("/suggest-target", response_model=SuggestTargetResponse)
async def suggest_target(req: SuggestTargetRequest) -> SuggestTargetResponse:
    if not req.pages:
        return SuggestTargetResponse(suggestions=[])

    listing = [{"title": p.title, "summary": p.summary[:100]} for p in req.pages[:200]]
    user = "## 知识库页面\n" + json.dumps(listing, ensure_ascii=False, indent=1)
    try:
        raw = await complete_json(prompts.SUGGEST_TARGET_SYSTEM, user,
                                  task="suggest_target", temperature=0.4, max_tokens=1200)
    except LLMError as e:
        raise HTTPException(502, f"推荐岗位失败：{e}") from e

    out: list[SuggestedTarget] = []
    for s in raw.get("suggestions") or []:
        if not isinstance(s, dict):
            continue
        title = str(s.get("title") or "").strip()
        if not title:
            continue
        out.append(SuggestedTarget(
            title=title[:60],
            company=str(s.get("company") or "")[:60],
            reason=str(s.get("reason") or "")[:200],
        ))
    return SuggestTargetResponse(suggestions=out[:3])
