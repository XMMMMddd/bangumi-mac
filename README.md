# Bangumi Mac

一个原生 macOS 追番客户端，计划支持 Bangumi 收藏与分集进度、番剧搜索与放送、评分和短评。

Chrome 扩展将读取已适配网站的分集和播放进度。Mac App 在识别到对应的 Bangumi 分集并判定看完后自动点格子，遇到匹配不清的记录再请用户确认。国内 B 站是首批接入来源之一，其他网站可逐步加入。

## 本地运行

当前仓库包含 SwiftUI 应用入口。运行需要 macOS 14 或更新版本以及包含 Swift 6 的 Xcode 命令行工具。

```sh
make run
```
