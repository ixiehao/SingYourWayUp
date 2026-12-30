# 官网维护

官网静态文件位于 `website/`，英语是第一语言并放在根路径（`website/index.html`），简体中文、日语和韩语分别在 `website/zh/`、`website/ja/`、`website/ko/`。公开地址和下载链接以 GitHub 仓库及正式版本实际发布为前提；`.github/workflows/pages.yml` 在推送到 `main` 且改动 `website/**` 或该工作流时，把 `website` 目录部署到 GitHub Pages。

> v3（2026-12-26）改版说明：参考兄弟项目 NextFramePlayer 官网重做了整套设计系统——语义 token + 纯 CSS 暗色模式、暗色 hero 带、页头三段式（brand + 章节导航 + 语言胶囊组）、导入双表、快捷键与难度卡、FAQ 手风琴、暗色页脚；favicon 与页头 logo 改用带紫色底板的应用图标 `logo.png`（应用图标真身，浅色背景下清晰可见）；这与「页眉品牌标识须透明底」的通用约定不同，是否改回透明底版本待确认。404、robots.txt（显式允许 AI 爬虫）、llms.txt、sitemap `lastmod` 与 JSON-LD（SoftwareApplication + WebSite + FAQPage）均已补齐。

## 截图与图标

四语页面共用同一组真实界面截图，均放在 `website/assets/`：

- `practice.webp`（2400 × 1233，无损）：英文界面练唱窗口，日语歌曲《春の小川》（1912 年文部省唱歌，公有领域）逐句对齐，歌词上方是假名、下方是罗马字，右栏显示第 1 句的时间范围。用于首屏 hero（`fetchpriority="high"`）。
- `calibrate.webp`（2400 × 1233，无损）：英文界面逐句校准，含波形、句界和句界工具。用于暗色「外语歌」带。
- `settings.webp`（540 × 668，原生）：英文设置窗口，含「学习过关」开关、本机组件状态和当前版本。用于「安装」一节。
- `logo.png`（256 × 256）：带紫色底板的应用图标，从 `Resources/SingYourWayUp.icns` 解包（`iconutil -c iconset` 后取 `icon_256x256.png`），用作 favicon、`apple-touch-icon` 和页头 logo。
- `share-en/zh/ja/ko.png`（1200 × 630）：og/twitter 分享图，采用全产品统一社交卡模板（见下文「预览与验证」）：深紫渐变底 + 薄荷强调色，与紫色图标协调；右侧为练唱界面截图。
- `yomigoyomi.png`（226 × 226）：Yomigoyomi 应用图标，从安装版 `/Applications/Yomigoyomi.app` 的 `Yomigoyomi.icns` 用 `iconutil` 解包取 `icon_256x256.png` 并裁掉 15px 透明边；用于 `#languages` 暗带 `.related` 推荐卡（四语同图）。

截图管线：2× Retina 窗口截取（`screencapture -x -o -l <窗口编号>`）后缩放到 2400 宽，用 cwebp 压成无损 WebP（`cwebp -lossless -m 6 -q 100`）。截图必须使用隔离的数据目录（`SINGYOURWAYUP_DATA_DIR=<目录>` 直接启动二进制，或用注入该环境变量的启动器），曲库只保留可以公开的示范曲目，画面里不出现个人曲库、文件路径或用户偏好；`open -n --env` 与 shell 前缀传环境变量在部分环境会被丢弃，会写到真实曲库。示范曲《春の小川》为公有领域（作词高野辰之/作曲冈野贞一，均逝世超 70 年；采用 1912 年原词，非 1942 年仍受版权保护的改词版），音频为自研脚本合成的正弦泛音原创旋律，歌词数据（注音/罗马字/翻译）随曲库 JSON 一并构造。替换截图时保持文件名和尺寸不变，若尺寸变化，同步更新四个页面里的 `width`、`height` 和 `alt`。

## 页面结构

四个页面同构（四页 class 集合一致），顺序一致：`.skip` 跳转链接 → `.site-head`（`.brand` + `.site-nav` 章节导航 Features/Languages/Practice/Install/FAQ + `.langs` 语言胶囊组）→ `.hero` 暗色带（`.eyebrow-tags` 标签行、h1、`.lede`、CTA、`.hero-meta` 事实行、主截图 `.shot-frame`）→ `.proof-bar` 三栏实证 → `#how` 三步 → `#features` 六张功能卡（`.band-tint`）→ `#import` 音频/歌词双表格卡 → `#languages` 暗色带（`.lang-grid` + 校准截图）→ `#practice`（`details.shortcuts` 快捷键 + `.levels` 难度三卡 + `.fine` 口径）→ `#install`（`.install-grid` 设置截图 + `.req` 两卡 + `.closing` 暗色收尾卡）→ `#faq` 九条 `details.faq-item`（id：faq-free/models/privacy/lyrics/align/foreign/library/gatekeeper/music）→ `.site-foot` 暗色页脚（三栏 + `.legal`；第三列在英文/日文/韩文页只列语言切换，简体中文页额外保留「使用指南」链接指向 `docs/guide.zh-CN.md`——中文指南不放在其它语言页，避免非中文读者看到中文链接）。同作者应用 Yomigoyomi 的互链有两处：`#languages` 暗色带末尾的介绍卡 `.related`（`.related-logo` 为 Yomigoyomi 应用图标 `assets/yomigoyomi.png`、kicker「同作者的另一款应用」、h3、正文与 `.button.button-ghost` 链接；四语各指向对应语言页：日语 `/ja/`、简体中文 `/zh-hans/`，韩语链英文页并在链接文字标注「영문」），以及 `.site-foot` 页脚「项目」列表中的同作者链接。`.related` 只用暗带 token（`--c-on-band`、`--c-on-band-dim`、`--c-accent-band`、`--c-on-band-line-strong`），亮暗主题通用；断点 900 时按钮落到正文下方，560 时单列、按钮满宽。

样式集中在 `website/styles.css`：raw 色与语义 token 分离，暗色是 `@media (prefers-color-scheme: dark)` 纯 CSS 重写 token，无 JS；`.band-tint` 与 `.band-ink` 自带与 section 顶距对称的 `padding-bottom`，保证色带内的卡片不贴颜色边界；hero 暗带同样有 `.wrap` 的 `padding-bottom`，主截图 `.shot-frame` 为四角圆角的悬浮卡片、不满出血贴带底；`.install-grid` 与 section head 之间保持与其他内容网格一致的 40px 间距；`.section` 统一带 `padding-bottom`（40–64px），普通区块的卡片与下一色带的颜色边界之间不再贴边（此前只有顶距）；`#faq` 的 `.faq-list` 为两列等宽（`repeat(2, minmax(0, 1fr))`，`align-items: start` 让展开的问答不拉伸同行另一条），720 断点回落单列；`.site-foot` 的 `margin-top` 归零，由 FAQ 自身的底距分隔，避免页脚前叠加双倍留白；断点 1000（页头两行，章节导航横向滚动）/900（分栏与表格单列）/720（proof-bar 与 FAQ 单列）/560（按钮全宽）。改版时四页一起改，并保持各语言的 `lang`、`hreflang` 互链、`canonical`、`og:image`（`share-en/zh/ja/ko.png`）和相对路径正确。英文页的 `assets/...` 在子语言页面写成 `../assets/...`。

## 结构化数据与站点文件

- 每页 head 内嵌 JSON-LD `@graph`：`SoftwareApplication`（名称、alternateName、系统要求、版本 0.1.49、0 USD offer、MIT license、downloadUrl、screenshot）+ `WebSite` + `FAQPage`。FAQPage 的九问九答必须与页面上可见的 FAQ 逐条一致，改 FAQ 时两处同步。
- `sitemap.xml` 只列四个规范 URL，各附 `lastmod`（本次 2026-12-30）与四语 `xhtml:link`（`en`、`zh-Hans`、`ja`、`ko` 及 `x-default`）互指。
- `robots.txt` 全站 Allow 并显式欢迎 AI 爬虫（GPTBot、OAI-SearchBot、ChatGPT-User、ClaudeBot、Claude-SearchBot、Claude-User、Claude-Web、anthropic-ai、PerplexityBot、Google-Extended、Applebot、Applebot-Extended、CCBot），附 Sitemap 行。
- `llms.txt` 汇总产品事实（要求、格式、模型、快捷键、隐私口径），`Pages` 段链接四语 Markdown 镜像，供 AI 检索。
- 四个语言目录各有一份 `index.md` Markdown 镜像（标题、`>` 摘要、`<canonical>`、流程/功能/导入/练习/安装/下载与源码）。每页 head 同时声明 `<link rel="alternate" type="text/markdown" href="…/index.md">`（子语言在各自目录下）与 `<link rel="describedby" type="text/plain" href="…/llms.txt">`；改正文事实时同步镜像。
- `404.html` 无索引（`noindex`），列四语入口，复用主样式。
- 每页 head 带 `theme-color` 双值（亮 `#f6f4f9` / 暗 `#141019`）与 `color-scheme`。

## 预览与验证

从项目根目录运行 `python3 -m http.server 8000 --bind 127.0.0.1 --directory website` 可预览根路径与 `zh/`、`ja/`、`ko/`。四份 1200 × 630 分享图通过 `python3 scripts/make-social-cards.py` 重新生成：版式来自 `scripts/social_card_template.py`（与 NextFramePlayer 等产品共用同一份统一模板，品牌区 + 51px 两行标题 + 描述 + 右侧截图框），本仓库只改配色与四语文案——底色取图标紫 `#1C0E3E → #4B1A96`，强调色用图标薄荷 `#5FE3C0`，渲染走无头 Chrome。

发布前检查：四语正文、`lang`/`title`/`description`/H1/canonical/双向 `hreflang`；桌面（1440）与手机（390）两种宽度、亮暗两个主题的整页截图与文字抽查（暗色可临时把 styles.css 里的 `prefers-color-scheme: dark` 改成 `all` 生成副本验证，验证完删副本）；正文对比度 ≥ 4.5:1；JSON-LD 可解析且与可见 FAQ 一致；站内相对链接与锚点全部命中。公开部署后回读页面和素材。
