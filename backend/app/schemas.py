"""数据契约。

iOS 端与此文件一一对应；JSON 统一用 snake_case，
Swift 侧用 JSONDecoder.keyDecodingStrategy = .convertFromSnakeCase 消费。
"""
from __future__ import annotations

from typing import Literal, Optional

from pydantic import BaseModel, Field

AtomType = Literal[
    "project", "role", "achievement", "skill", "education", "certificate", "award"
]


# --------------------------------------------------------------------------
# 输入：从 ima 读到的一条素材（ima 已解析好的文本）
# --------------------------------------------------------------------------
class SourceDoc(BaseModel):
    source_id: str = Field(description="我方内部 ID")
    external_id: str = Field(default="", description="ima 的 media_id，用于回溯")
    title: str = ""
    text: str = Field(description="ima 返回的解析后文本")
    media_type: Optional[int] = None


# --------------------------------------------------------------------------
# 经历原子：知识库最小单元
# --------------------------------------------------------------------------
class Evidence(BaseModel):
    source_id: str
    external_id: str = ""
    quote: str = Field(description="原文中的片段，必须逐字来自素材")
    locator: str = Field(default="", description="段落号 / 页码 / 时间戳")


class Metric(BaseModel):
    name: str
    before: Optional[str] = None
    after: Optional[str] = None


class ExperienceAtom(BaseModel):
    atom_id: str
    type: AtomType = "achievement"
    title: str
    org: Optional[str] = None
    role: Optional[str] = None
    period_start: Optional[str] = None  # YYYY-MM
    period_end: Optional[str] = None
    summary: str = ""
    metrics: list[Metric] = Field(default_factory=list)
    skills: list[str] = Field(default_factory=list)
    evidence: list[Evidence] = Field(default_factory=list)
    status: Literal["auto_extracted", "user_confirmed", "user_edited"] = "auto_extracted"
    confidence: float = 0.0
    # 这条经历**本身多硬**（0~1），由知识库页面带过来。
    # 用途：知识库页面太多、塞不进上下文时，按它从低到高丢弃（静默截断）。
    importance: Optional[float] = None


class ExtractRequest(BaseModel):
    docs: list[SourceDoc]


class ExtractResponse(BaseModel):
    atoms: list[ExperienceAtom]
    stats: dict = Field(default_factory=dict)


# --------------------------------------------------------------------------
# 简历
# --------------------------------------------------------------------------
class Bullet(BaseModel):
    text: str
    citations: list[str] = Field(default_factory=list, description="支撑这条 bullet 的 atom_id")
    # 来源的**可读标题**，客户端直接展示 —— 不必拿 ID 反查
    source_titles: list[str] = Field(default_factory=list)
    judge_score: float = 0.0


class ResumeItem(BaseModel):
    atom_id: str
    title: str = ""
    org: Optional[str] = None
    role: Optional[str] = None
    period: str = ""
    bullets: list[Bullet] = Field(default_factory=list)
    # 简历只有 2 页，超页时要按分数决定舍弃谁 —— 这两个分由模型在生成时顺便打。
    # 必须是「可选」：字段缺失时不能让整个响应解不出来（客户端也按 Optional 解）。
    importance: Optional[float] = Field(default=None, description="这段经历本身多硬 0~1")
    relevance: Optional[float] = Field(default=None, description="跟本次 JD 多贴 0~1")


class ResumeSection(BaseModel):
    name: str
    items: list[ResumeItem] = Field(default_factory=list)


class PersonProfile(BaseModel):
    name: str = ""
    headline: str = ""
    email: str = ""
    phone: str = ""
    city: str = ""


class GenerateRequest(BaseModel):
    jd: str = ""
    target_title: str = ""
    target_company: str = ""
    atoms: list[ExperienceAtom]
    profile: PersonProfile = Field(default_factory=PersonProfile)
    template_id: str = "modern"


class GenerateResponse(BaseModel):
    resume_id: str
    target_title: str
    target_company: str
    keywords: list[str]
    sections: list[ResumeSection]
    ats_score: int = 0
    ats_missing: list[str] = Field(default_factory=list)
    dropped: list[str] = Field(default_factory=list, description="模型主动跳过的（与岗位无关）")
    blocked: list[str] = Field(default_factory=list, description="被反幻觉校验拦下的（缺出处/数字对不上）")
    profile: PersonProfile


# --------------------------------------------------------------------------
# AI 访谈官
# --------------------------------------------------------------------------
class InterviewTurn(BaseModel):
    role: Literal["ai", "user"]
    text: str


class InterviewNextRequest(BaseModel):
    jd: str = ""
    known_atoms: list[ExperienceAtom] = Field(default_factory=list)
    history: list[InterviewTurn] = Field(default_factory=list)
    asked_count: int = 0


class InterviewQuestion(BaseModel):
    question: str
    why: str = Field(default="", description="为什么问这个（给用户看的）")
    gap: str = Field(default="", description="补的是哪块空白")
    done: bool = False


class InterviewAnswerRequest(BaseModel):
    question: str
    answer: str
    jd: str = ""
    source_id: str = "interview"


class HealthResponse(BaseModel):
    ok: bool
    mock: bool
    model: str
    llm_configured: bool


# --------------------------------------------------------------------------
# 素材 → wiki 页面
# --------------------------------------------------------------------------
class ExistingPage(BaseModel):
    id: str
    title: str
    summary: str = ""
    body: Optional[str] = None   # 仅隐私清理等需要精确定位的场景才下发


class ToWikiRequest(BaseModel):
    sources: list[SourceDoc]
    existing_pages: list[ExistingPage] = Field(default_factory=list)


class WikiPageDraft(BaseModel):
    action: Literal["create", "merge"] = "create"
    target_page_id: Optional[str] = None
    title: str
    type: str = "note"
    tags: list[str] = Field(default_factory=list)
    body_markdown: str = ""
    links: list[str] = Field(default_factory=list)
    metrics: list[Metric] = Field(default_factory=list)
    source_refs: list[dict] = Field(default_factory=list)
    # 这一页本身有多重要（0~1）—— 整理时顺手打，**跟求职目标无关**。
    # 展示在知识库页面上；也是上下文超限时决定丢哪一页的依据。
    importance: Optional[float] = None


class ToWikiResponse(BaseModel):
    pages: list[WikiPageDraft]
    skipped: list[str] = Field(default_factory=list)
    stats: dict = Field(default_factory=dict)


# --------------------------------------------------------------------------
# 问知识库（访谈官也要能回答用户的问题）
# --------------------------------------------------------------------------
class AskPage(BaseModel):
    title: str
    body: str = ""


class AskRequest(BaseModel):
    question: str
    pages: list[AskPage] = Field(default_factory=list)


class AskResponse(BaseModel):
    answer: str
    used_titles: list[str] = Field(default_factory=list)


# --------------------------------------------------------------------------
# 访谈官直接操作简历：自然语言 → 结构化动作
# --------------------------------------------------------------------------
class AgentAction(BaseModel):
    """访谈官从用户一句话里解析出的**一个**可执行动作。

    为什么要做成结构化的：让模型直接改数据不可控。这里只让它**表达意图**，
    真正落地由 App 执行 —— 每一步都可校验、可撤销。
    """
    type: Literal[
        # 简历侧
        "add_item", "add_new", "delete_item", "delete_bullet", "delete_module",
        "edit_item", "edit_bullet", "edit_profile", "delete_profile", "generate",
        # 知识库（wiki 页面）侧
        "list_pages", "read_page", "create_page", "edit_page", "replace_text",
        "delete_page", "merge_pages",
        # 只读查询与优化
        "list_resume", "polish_bullet",
    ]
    page_title: str = Field(default="", description="add_item / edit_page / delete_page：知识库页面标题（逐字）")
    page_titles: list[str] = Field(default_factory=list,
                                   description="merge_pages：要归纳到一起的知识库页面标题（逐字，至少 2 个）")
    page_type: str = Field(default="", description="create_page：experience / project / role / skill / company / person / education / strength / note")
    section: str = Field(default="", description="add_new：放进哪个模块（专业技能/个人优势/…）")
    item_title: str = Field(default="", description="要操作的那条经历的标题（用于定位）")
    field: str = Field(default="", description="edit_item：title / org / role / period；edit_page：title / body；edit_profile：name / headline / email / phone / city")
    old: str = Field(default="", description="edit_bullet / delete_bullet / polish_bullet / replace_text：原文片段，用来精确定位")
    new: str = Field(default="", description="改后的内容")
    mode: str = Field(default="", description="edit_page：append（追加一段，默认）/ replace（整段替换）")
    query: str = Field(default="", description="list_pages：按关键词过滤；留空表示列出全部")


class AgentRequest(BaseModel):
    utterance: str = Field(description="用户说的那句话")
    resume_summary: list[dict] = Field(default_factory=list)
    pages: list[ExistingPage] = Field(default_factory=list)


class AgentResponse(BaseModel):
    reply: str = ""
    actions: list[AgentAction] = Field(default_factory=list)


# --------------------------------------------------------------------------
# 归纳总结：把散在好几页里的相关内容并成一页
# --------------------------------------------------------------------------
class SummarizePage(BaseModel):
    title: str
    body: str = ""
    tags: list[str] = Field(default_factory=list)


class SummarizeRequest(BaseModel):
    pages: list[SummarizePage]
    new_title: str = Field(default="", description="合并后的标题；留空则由模型取")
    existing_pages: list[ExistingPage] = Field(default_factory=list)


class SummarizeResponse(BaseModel):
    title: str
    body_markdown: str
    tags: list[str] = Field(default_factory=list)
    links: list[str] = Field(default_factory=list)
    # 哪些源页面**一个字都没被用上** —— 用来提醒"可能归纳丢东西了"
    unused_titles: list[str] = Field(default_factory=list)


# --------------------------------------------------------------------------
# 润色一条简历要点：按目标岗位重写表达，但不得新增事实
# --------------------------------------------------------------------------
class PolishRequest(BaseModel):
    bullet: str
    jd: str = ""
    source_text: str = Field(default="", description="这条要点引用的知识库正文，用来跑数字门")


class PolishResponse(BaseModel):
    bullet: str
    changed: bool = False
    rejected_reason: str = ""


# --------------------------------------------------------------------------
# 空白简历时推荐一个值得投的岗位
# --------------------------------------------------------------------------
class SuggestTargetRequest(BaseModel):
    pages: list[ExistingPage] = Field(default_factory=list)


class SuggestedTarget(BaseModel):
    title: str
    company: str = ""
    reason: str = ""


class SuggestTargetResponse(BaseModel):
    suggestions: list[SuggestedTarget] = Field(default_factory=list)
