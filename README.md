# AI 简历 · 从经历到简历

导入项目记录和工作笔记，按岗位整理候选经历，再核对来源、编辑简历并导出 PDF。

![素材导入 → 经历整理 → 简历校对](flow.svg)

## 从笔记到简历的一次改写

下面用虚构的项目记录演示如何复核数字。原始笔记写着「我把周报汇总改成自动处理，每周从 2 小时缩短到 30 分钟」。

```mermaid
flowchart LR
    A[项目笔记] --> B[提取行动与结果]
    B --> C{数字有依据吗}
    C -->|有| D[写入简历]
    C -->|缺少依据| E[回到原文补充]
    E --> B
    D --> F[预览 PDF]
```

**可写入简历的表述**　实现周报自动汇总，将每周处理时间从 2 小时缩短至 30 分钟。原文没有提供团队规模或费用数据，这两项应留空。

## 先用样例数据体验

无需模型密钥即可检查后端启动和请求流程。建议用 Python 3.11 或更新版本。

```sh
cd backend
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
LLM_MOCK=1 python -m uvicorn app.main:app --host 127.0.0.1 --port 8756
```

打开 [接口文档](http://127.0.0.1:8756/docs) 查看可用请求。样例模式用于验证流程，生成内容不能作为真实工作经历。

## 在 iPhone 上使用

1. 用 Xcode 打开 `ios/ResumeAI.xcodeproj`，为主应用和分享扩展选择签名团队。按自己的账号配置 Bundle ID、App Group 与 iCloud 容器。
2. 模拟器可连接本机的 8756 端口。真机需要单独配置可访问的受信地址和后端监听范围。
3. 先导入一份脱敏的项目笔记。例如写明你负责的模块、改进前后的耗时和统计周期，生成后逐项比对数据，再导出 PDF。

## 真实模型与隐私

在后端运行环境设置 `LLM_BASE_URL`、`LLM_MODEL` 和 `LLM_API_KEY`，关闭 `LLM_MOCK`。可用 `LLM_MODEL_EXTRACT` 单独指定提取模型。启用外部模型前，确认素材可以交给该服务处理。

文档解析见 `backend/app/parsers.py`，提示词见 `backend/app/prompts.py`，知识库与 PDF 导出逻辑位于 `ios/ResumeAI/Services`。
