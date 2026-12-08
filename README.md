# Bangumi Mac

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue?logo=apple)
![Arch](https://img.shields.io/badge/arch-Apple%20Silicon%20%7C%20Intel-lightgrey)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift&logoColor=white)
[![GitHub Release](https://img.shields.io/github/v/release/XMMMMddd/bangumi-mac)](https://github.com/XMMMMddd/bangumi-mac/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/XMMMMddd/bangumi-mac/total)](https://github.com/XMMMMddd/bangumi-mac/releases)
[![License](https://img.shields.io/github/license/XMMMMddd/bangumi-mac)](LICENSE)

一个为 macOS 原生体验打造的 SwiftUI 追番客户端——把 Bangumi 追番管理、放送日程、季度观看统计和 B 站自动点格子收进轻巧的桌面应用与菜单栏里。

## 主要特性

- **追番看板与放送日程**：一屏查看「继续观看」进度条、每日放送时间表以及季度/全部观看统计。
- **完整追番管理**：浏览每日放送，按中文名或原名搜索番剧，查看详情、分集与公开短评；连接账号后管理「在看、想看、看过、搁置、抛弃」，支持逐集标记、一键「全部看完」与评分短评。
- **B 站看番自动点格子**：配合随附 Chrome 扩展统计真实播放进度，自动对齐番剧与投稿分集并同步到 Bangumi，未收藏条目可自动加入「在看」。
- **手机/网页观看历史同步与追番导入**：自动筛查 B 站观看历史送入「待确认」，已确认过的番剧后续分集可自动同步；支持从 B 站「追番追剧」页面一键核对导入。
- **原生与离线友好**：支持 Apple Silicon 与 Intel 双架构、菜单栏快速控制、登录时启动、系统钥匙串令牌存储、封面图片镜像以及本地缓存。

## 安装

打开 Bangumi Mac 的 DMG，将 App 拖到「应用程序」。适用于 macOS 14 及以上的 Apple 芯片和 Intel Mac。

Chrome 扩展随 App 附带。从「应用程序」打开 Bangumi Mac，在「设置 → Chrome 自动同步」点击「注册并复制扩展路径」。打开 `chrome://extensions`，启用「开发者模式」，点「加载已解压的扩展程序」。按 ⌘⇧G 粘贴路径并选择该文件夹。

使用 `make release` 可以在 `.build/releases` 生成通用版 DMG。本地构建默认采用临时签名。有签名证书时，可通过 `SIGN_IDENTITY` 指定同一个签名身份来构建后续版本。

## 本地运行

运行需要 macOS 14 或更新版本、Swift 6 工具链和支持 macOS 14 的 SDK。

```sh
make run
```

首次使用收藏功能时，在侧栏点「连接 Bangumi」，按设置窗口的链接申请访问令牌，然后将它填在 App 内。令牌保存在 macOS 钥匙串。App 启动时静默恢复登录。如果升级后 macOS 要求重新授权，可在「设置 → Bangumi 账号」点击「授权读取已保存的令牌」。

可在「设置 → 通用」开启「登录 macOS 时启动」。macOS 会在下一次登录时打开 App。

App 运行时可从 macOS 菜单栏查看待同步队列和最近同步的分集，开关自动点格子，或打开同步记录。需要隐藏图标时，在「设置 → 菜单栏」关闭。

在「设置 → 封面图片」可启用图片镜像。启用后，公开的 Bangumi 封面通过 wsrv.nl 获取，镜像失败时尝试加载原图。默认直连。

封面缓存在 macOS 的用户缓存目录，搜索、收藏、每日放送和详情共用。同一封面 30 天内直接从本地读取，之后尝试更新。离线时仍可显示已缓存的封面。缓存最多约 128 MB，超出时优先清理较早缓存的图片。

「我的追番」按 Bangumi 账号缓存各分类已加载的收藏、进度和封面地址。切回列表或重开 App 时先显示本地数据，超过 5 分钟后再次打开列表会在后台刷新。App 内修改收藏或同步观看进度后会提前更新，也可以点右上角刷新立即请求最新数据。

## Chrome 自动点格子

1. 在项目目录运行 `make chrome-host`，构建 App 并为本机 Chrome 注册连接。项目移动后重新运行一次。
2. 在 Chrome 打开 `chrome://extensions`，打开「开发者模式」，选择「加载已解压的扩展程序」，选中项目里的 `ChromeExtension` 文件夹。点扩展图标可以检查连接。
3. 在 Mac App 连接 Bangumi，刷新此前打开的 B 站番剧页面后照常观看。同步结果和待确认记录在 App 侧栏「自动同步」。

扩展根据播放器中的实际分集识别 `ss…` 和 `ep…` 页面。累计实际播放满全片时长的 50% 时，扩展就会提交记录。可在 Chrome 扩展弹窗用滑块将比例调到 10%–95%。分段观看可累计，快进跳过及重复观看的区间不会额外计入。App 核对作品后，会根据集号、标题、日期和时长对齐两边的分集列表。无法确定的记录会进入「待确认」，可按分集记住确认结果。

要立即标记当前正片，可以点 Chrome 扩展里的「设为在看并标记本集」。这会把作品的收藏状态设为「在看」，并将当前分集标为「看过」。遇到匹配不清的记录，可在 Mac App 的「待确认」选择对应分集。

同样支持 B 站标作「全片」的单部动画电影。App 会把正片对到 Bangumi 的分集。未收藏的条目默认先自动加入「在看」，然后标记该集。已收藏条目的原有收藏状态保留。可在设置中关闭自动加入。Chrome 扩展不会读取 Bangumi Token。

个人投稿的多 P 番剧和标题中有明确集号的单集投稿也可自动记录。确认为连续剧集的多 P 投稿，如果一集长于 24 分钟，就只统计前 24 分钟，默认累计看满其中的 12 分钟后提交。其他可自动识别的投稿以实际时长为基准。合并集、拆分集和拆成多个 P 的电影或剧场版可在 App 内人工核对。

手机和 Chrome 登录同一个 B 站账号后，扩展会在 Chrome 启动时自动筛查最近 90 条观看历史，并每隔约 5 分钟检查更新。已看完或断点达到观看比例的动画会送到 Mac App 的「待确认」。Dock 图标有红色数字时，点击图标即可打开「待确认」，核对后点「确认看过」。同一部动画或之前已确认过对应的番剧，之后从历史读到的新分集会自动同步，无需每集再确认。从历史读到的断点只用于筛选。如果 B 站只保留了最近一集的记录，扩展只会列出那一集。

在 Chrome 中打开自己的 B 站「追番追剧」页面，可通过扩展读取追番列表，再到 Mac App 的「导入 B 站追番」核对并导入。

## 开源许可

Bangumi Mac 的项目源码和图标采用 [MIT 许可证](LICENSE)。

B 站与 Bangumi 的条目对照表改编自 [Bangumi Data](https://github.com/bangumi-data/bangumi-data)，适用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。见[数据署名](Resources/BilibiliBangumiMap-Attribution.txt)。
