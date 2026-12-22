# 从现有用户到立项决定

2026-12-19 公开资料核查，供团队复盘。本文记录判断依据，后续项目应重新核对版本和价格。检索使用公开搜索、Reddit 原帖、官方文档、插件商店和定价页。没有访问私有客户系统，没有投放或联系客户。

**决定：暂停通用询价比价助手的新开发和宣发。** 目前可以核对到手工搬运、编码对齐和漏项问题。尚未找到对本项目的付款、采购预算或具体试点承诺。下一步只验证一件事：批发商更新供应商价格时，现成工具是否仍会漏掉足以造成采购损失的异常。

## 在哪里找到用户

下表按不同原帖计数。同一讨论里的评论、供应商自荐或转载不增加样本数。7 个帖子涉及不同任务，不能合并当作同一产品的市场样本。发帖人的身份和采购权未经独立确认。没有可核实的付费转化率。

| 入口与样本 | 已观察到的行为 | 推翻立项的线索 |
| --- | --- | --- |
| r/Odoo，2 帖 | 一名用户每 3 至 6 个月更新 2,000 至 50,000 行，手动用 SKU 对照外部 ID。[原帖](https://www.reddit.com/r/Odoo/comments/1m148r0) 另一名用户有一万多种产品，询问如何用表格更新。[原帖](https://www.reddit.com/r/Odoo/comments/1u3kcyz/updating_products/) | 第二帖只支持批量维护痛点。先核对[官方导入流程](https://www.odoo.com/documentation/19.0/applications/inventory_and_mrp/purchase/products/pricelist.html)及[现有插件](https://apps.odoo.com/apps/modules/20.0/vendor_pricelist_import)，后者声称可匹配供应商编码、条码或内部编号，预览价格变化和异常。 |
| r/procurement，2 帖 | [采购人员抱怨从 PDF 反复复制到 Excel](https://www.reddit.com/r/procurement/comments/1mr3p0x/better_way_to_compare_supplier_quotes/)。[另一讨论关注怎样让报价可以比较](https://www.reddit.com/r/procurement/comments/1w1lwdg/what_fields_make_supplier_quotes_comparable/)。 | 要先算整理原件的时间。只测标准 CSV 会把最费时的一步留给用户。供应商统一模板、运费与单位换算表都要进对照组。 |
| r/estimators，2 帖 | [总包估价员的比标方式](https://www.reddit.com/r/estimators/comments/1jk85xd/talk_to_me_about_your_love_of_bid_leveling_gc/)和[分包报价核对](https://www.reddit.com/r/estimators/comments/1n9jlgk)显示范围与漏项也影响决策。 | [Procore 已有比标功能](https://support.procore.com/products/online/user-guide/project-level/bidding/tutorials/level-bids-for-a-bid-form)。公司披露 [2025 年末有 17,850 家 organic customers](https://investors.procore.com/news/news-details/2026/Procore-Announces-Fourth-Quarter-and-Full-Year-2025-Financial-Results/)，其中多少受这个问题困扰未知。 |
| r/QuickBooks，1 帖 | [用户询问值得购买的预算与实绩报表插件](https://www.reddit.com/r/QuickBooks/comments/1kkvbc3)。这是购买意向。 | [Intuit 已有 AI 自定义报表](https://quickbooks.intuit.com/learn-support/en-us/help-article/form-941/create-custom-reports-intuit-intelligence/L2QRdeHBg_US_en_US)。需先核对具体套餐和缺失字段。 |

**优先查 Odoo 实施商。** [批发零售合作伙伴目录](https://www.odoo.com/partners?industry=wholesale-retail-7)在检索快照中显示全球 4,571 项，动态筛选数只能用来定位渠道。符合业务条件、能触达且愿意付钱的单位数量均未知。复查可用检索词 `site:reddit.com/r/Odoo supplier pricelist external id`、`site:apps.odoo.com vendor price list import preview`、`site:reddit.com/r/procurement comparing quotes PDFs Excel`，另查已解决工单。

**接口判断。** [Odoo 19 外部 API](https://www.odoo.com/documentation/19.0/developer/reference/external_api.html)有套餐限制。[Odoo 20 AI Purchase Agent](https://apps.odoo.com/apps/modules/20.0/novator_purchase_agent)标价 149 美元一次，需自备 AI 密钥，面向 Odoo.sh 或自托管环境。核对客户实际版本、托管方式和已有插件后再判断缺口。插件商店说明尚未实测。

## 定价与停止条件

[QuoteStack](https://quotestack.app/)公开标价 25 加元/月，至多 3 名成员；[Umbiko](https://umbiko.ai/en)列出最长三个月 Pilot 为 350 欧元加每人 50 欧元，Team 为 500 欧元加每人 75 欧元。不同服务范围和计费周期不直接换算。没有这些厂商的真实成交价，也没有本项目客户的预算证明。

下面是待证伪的报价假设，币种为人民币。先按批次试算，低频换价单独验证复购。假设每批人工 1 小时 × 100 元，计算与支持 20 元，固定准备成本 1,200 元，尚未计税费、退款和渠道分成。

| 方案 | 单位贡献假设 | 回本条件 | 否决条件 |
| --- | --- | --- | --- |
| 299 元/批，含一次异常复核 | 299 − 120 = 179 元 | 至少 7 批 | 买家拒付，或人工与其他变动成本合计达到 299 元 |
| 499 元/月，最多 3 批 | 满额使用时 499 − 3 × 120 = 139 元 | 至少 9 个付费客户月 | 客户数月才换价一次或无持续任务，停止订阅测试 |

单批工时翻倍时，按次贡献降至 79 元，需 16 批才能覆盖准备成本。订阅满额每月亏 161 元。任何一项成本无法核对就标为未知，不能用于承诺利润。

## 先核验，再决定是否宣传

1. 产品访谈时请对方还原最近一次改价、错误后果、签字人和已付的替代费用。取得授权和脱敏原件后，用相同数据比较原生导入、插件和现有人工流程。从拿到原件开始计时，记录错配、漏报、复核时间、回退办法。只读对照，不写入客户系统。
2. 如已有工具满足要求，停止开发。否则请付款人确认一批的金额、范围和交付日期，或书面确认试点负责人、样本、日期及验收指标。试点承诺和实收单独统计。没有投入证据就保留验证状态。
3. 仅在用户审核渠道、账号、产品、网站、视频、测试和报价后执行。首选有换价项目的实施商，备选为允许调研的采购社区。A 讲“换价前查出错配编码”，B 讲“只复核价格跳变行”。统一入口为预约一次脱敏流程复核。视频从原始报价到异常行和导出结果，展示一次识别失败及如何纠正。
4. 建议先测 14 天，广告预算 0 元，按组织去重记录触达、合格会谈、获授权样本、书面试点、付款和退款。合格会谈须有真实换价经历、现用工具、下一次日期和预算归属。前 5 场合格会谈没有样本授权就停；2 次样本核验均可被现有工具覆盖就停。若根本没有合格会谈，只能判定渠道未验证。以上为实验设计，尚未执行。

## 团队复用

Myteam 用内置的[产品机会核验](../Sources/MyteamApp/Resources/Capabilities/product-discovery/GUIDE.md)执行上述核查。方法参考 [PM Skills 的访谈与假设验证](https://github.com/phuryn/pm-skills/tree/main/pm-product-discovery/skills)、[定价策略](https://github.com/phuryn/pm-skills/tree/main/pm-product-strategy/skills)、[首发客群和市场进入](https://github.com/phuryn/pm-skills/tree/main/pm-go-to-market/skills)及 [gstack 的问题追问](https://github.com/garrytan/gstack/blob/main/office-hours/SKILL.md)。无需安装外部技能。

每轮立项书末尾写一条可复用的核查方法。打开项目的「复盘」，检查、编辑并确认后才会加入后续调研，可从岗位能力切回原版。只保留方法和失效条件，原件、客户信息和本轮数字留在原项目。

## 0.26.1 实测记录

使用 MyteamCore 的项目派单、岗位能力、Codex 只读联网调用及结果回写，在独立空目录里询问 Odoo 批量换价机会。测试问题明确说明手头没有本项目付款凭据。测试未接入真实客户档案。

产品员工返回 2 条直接相关原帖和 1 条相邻需求。第一帖与上表的价格维护原帖重合。额外核实了[发帖人跟帖中更改供应商和价格后产生重复记录的描述](https://www.reddit.com/r/Odoo/comments/1ximbie/erreur_lors_de_limport_dune_liste_de_produit_sous/)及[家具零售商的目录导入问题](https://www.reddit.com/r/Odoo/comments/1jjwiyt)。后者不能直接支持换价需求。以上与上表分开统计。

调研回执进入「已回报」，投入记录为「未验证」。将原回执和测试用的乐观立项书在内存里一起回放，开发建议、市场、报价和宣发字段都齐全，系统仍指出缺少本项目投入，调用审批后无开发派单。验证范围为真实联网调研及模拟后续评审。未实测插件、未获得客户订单，未替用户发布任何内容。

## Myteam 0.26.6 · 从对话收录项目

点「项目 → 从对话发现」，核对名称、日期、来源和本人请求。打开项目页时后台读取已保存的索引，「刷新对话」会重新读取本机工具。可修改名称、填写简明目标、忽略或恢复候选。归入已有档案时可使用同名，留空说明保留原内容。取消收录只移除独立档案。

- 来源包括本机已索引的 Codex、Cursor、Claude Code 和 Myteam 群聊或直发的用户消息。跳过秘书私聊、自动派发和助手回复。没有同步到本机的对话无法参与。
- 只分析用户消息开头最多 600 字的首段，跳过检测到凭证的片段。按明确命名、已知名称、会话归属的顺序匹配。大小写、空格及常见连接符不影响归并。单次立项、开发、打样、交付请求或多条设计验证请求可形成候选。目录级归类可能包含其他话题，未点名的项目可能漏掉。
- 摘要列表最多显示每条请求的前 160 字。档案保存自填名称、说明、匹配键以及关联团队项目的 ID。请求摘录从原记录本地重建。收录不会触发员工运行、改写经营账或授予目录权限。
- 点「预览团队分工」核对目标、岗位与授权，再由用户决定是否开始。启动后原档案关联团队项目，相关请求在详情里展开。历史对话不自动发给员工。

### 项目物料
- 档案和团队项目共用经营页的产品物料。可直接在项目详情添加、编辑规格、单位、数量和单价。套装清单按一套交付范围核算，单价或数量缺失时不显示总成本。
- 取消收录保留经营页的产品和物料。重新收录时优先按档案编号匹配，其次匹配未关联的同名产品。确认分工沿用已有清单，不自动采购或记账。

### 全员技能「查找本地项目」

在真实工作台给任意员工或秘书发「帮我找出全部本地的项目」，或输入 `/projects`，后面可加项目名或资料名。项目页和在岗员工菜单也能直接打开。扫描由本机执行，不依赖模型登录，不把候选列表写入对话或外发。

- 扫描用户主目录下可读的工作文件夹、已绑定的本地共享目录与本次手动添加的目录。右上角「查找选项」可查看扫描范围、添加目录、重新扫描或只看未收录目录。默认跳过隐藏目录、系统和媒体库、符号链接、应用包、依赖、构建缓存和明显敏感的目录。未授权位置、缺少识别特征的项目可能漏查。
- 按版本库、构建清单、员工工作目录、本机会话路径及交付材料文件名识别。通用子目录如 center 可按小型 package.json 的名称识别。文件来自本地目录，未核实完整性、部署或验收。搜索框可以按名称、路径、物料文件名缩小范围。
- 左侧搜索并选择目录，右侧核对路径和资料。确认底部名称后点「收录项目」。同名时可点「关联已有项目」，也可改名后单独收录。已收录的目录直接点「打开项目」。点击路径旁的箭头或资料文件名可在访达中定位。关联不修改岗位工作目录、工具权限或团队任务。需要处理材料时仍按原有权限明确指定范围。

#### 交叉核对近期项目和版本

- 输入「最近在做的项目有哪些？」可直接筛选。「近期在做」指近 30 天同时有相关工作请求和本地资料更新的候选目录。多个目录可能属于同一档案，数量按目录统计。取消筛选可复查旧项目和缺少对话的资料。打开「查找选项」查看核对数量和未读取的位置。
- 扫描时刷新可访问的 Codex、Cursor、Claude Code 索引，结合群聊、员工直发和秘书收到的用户请求。按档案别名、工程名称、小型 package.json 和 README 首标题匹配。只按会话分类的证据需核对本机目录。推进请求没有点名时，可在同轮回复开头 240 字中匹配唯一的本地名称，标为「回复辅助匹配」。不展示回复正文，不根据回复新增项目或推断发布。每个目录最多展开最近 12 条请求。
- 版本依据为 package.json 或 Info.plist 的版本、目录版本及有明确标识的设计文档。直接子目录的版本按数字比较，单独归档的子项目不参与比较，设计文档单独标明。点击版本可定位原文件。版本缺失时留空。文件时间仅用作活跃度线索，不能证明已经上线。未同步的会话、远端独有文件、没有名称或版本标记的材料仍可能缺失。
