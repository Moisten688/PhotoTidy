# PhotoTidy（拾光）工程结构说明

本文档说明项目的目录结构、模块划分与命名约定，便于快速定位代码。

## 目录结构

```
PhotoTidy/
├── PhotoTidy.xcodeproj/                    # Xcode 工程（含单元/UI 测试 target + 共享 Scheme）
├── PhotoTidy/                              # App 源码
│   ├── App/
│   │   └── PhotoTidyApp.swift              # 应用入口
│   ├── Core/                               # 共享基础层（跨模块复用）
│   │   ├── Models/Models.swift             # 数据模型（PhotoItem、PhotoGroup、PendingReview）
│   │   ├── Services/
│   │   │   ├── PhotoLibraryService.swift   # 照片库访问、缩略图预热、系统相簿同步与删除
│   │   │   ├── ScanResultsStore.swift      # 分组扫描快照持久化（支持增量归类与重启恢复）
│   │   │   ├── CleanupStatsStore.swift     # 累计释放空间与清理数量持久化统计
│   │   │   └── ShareService.swift          # 原图/视频导出与系统分享 Sheet
│   │   ├── UI/DesignComponents.swift       # 通用卡片、拼贴预览、浮动提示等 UI 组件
│   │   └── ViewModels/AppViewModel.swift   # 全局视图模型与扫描/增量/同步编排
│   ├── Features/                           # 业务功能模块
│   │   ├── Browse/                         # ① 照片与视频浏览
│   │   │   ├── LibraryView.swift           # 顶部整理工作台、4 列网格、悬浮玻璃多选栏
│   │   │   ├── PhotoThumb.swift            # 高性能缩略图单元
│   │   │   └── PhotoDetailView.swift       # 全屏左右滑动浏览与缩放详情
│   │   ├── Organize/                       # ② 智能筛选整理
│   │   │   ├── LocationGroupingService.swift # 多源反向地理编码 + 本地缓存 + 粒度切换
│   │   │   ├── FaceGroupingService.swift   # Vision 本地跨照片人物身份聚类与自定义命名
│   │   │   ├── SimilarityService.swift     # 视觉指纹聚类（连拍/相似照片/相似视频/合并分组）
│   │   │   ├── QualityScorer.swift         # 最佳照片启发式质量打分
│   │   │   └── SmartView.swift             # 智能分组精选页（地点封面/人物头像墙/拼贴卡）
│   │   ├── Cleanup/                        # ③ 对比挑选与删除确认
│   │   │   ├── CompareView.swift           # 滑动/并排对比、一键轮播、内联视频播放、批量留最佳
│   │   │   ├── CompareZoomMath.swift       # 缩放平移边界钳制与切图焦点映射纯函数
│   │   │   ├── ReviewStore.swift           # 待清理队列持久化（标记/撤销/清空）
│   │   │   └── ReviewView.swift            # 空间节省成就、相似照片/视频分栏一键清理
│   │   └── Permission/                     # ④ 权限处理
│   │       └── PermissionView.swift        # 相册读写权限引导界面
│   ├── Views/                              # 根级视图
│   │   ├── MainTabView.swift               # 四个 Tab 根导航
│   │   └── SettingsView.swift              # 地点粒度、相似度阈值、缓存与隐私设置
│   ├── Assets.xcassets/                    # AppIcon 与资源目录
│   └── PrivacyInfo.xcprivacy               # Apple 隐私清单（UserDefaults 声明）
├── PhotoTidyTests/                         # 单元测试（8 个测试文件，55 条用例）
│   ├── CleanupStatsAndIncrementalTests.swift
│   ├── CompareZoomMathTests.swift
│   ├── FaceGroupingTests.swift
│   ├── LocationGroupingTests.swift
│   ├── ModelsTests.swift
│   ├── QualityScorerTests.swift
│   ├── ReviewStoreTests.swift
│   └── ScanResultsStoreTests.swift
├── PhotoTidyUITests/                       # UI 测试（1 条用例）
│   └── PhotoTidyUITests.swift
├── Branding/                               # 品牌图标与 SVG 资产
├── docs/
│   ├── media/                              # README 实机演示截图与 GIF/MP4 演示视频
│   └── sponsor/                            # 赞赏收款码（微信/支付宝）
├── README.md                               # 项目主页与使用说明
├── DESIGN.md                               # 初始设计文档
└── LICENSE                                 # MIT 开源协议
```

## 核心模块划分

| 模块 | 目录 | 职责 | 关键文件 |
|---|---|---|---|
| ① 照片与视频浏览 | `Features/Browse` | 整理工作台、4 列预热网格、多选批量操作、全屏详情 | `LibraryView`、`PhotoThumb`、`PhotoDetailView` |
| ② 智能筛选整理 | `Features/Organize` | 地点/人物/连拍/相似照片/相似视频分组、质量打分 | `LocationGroupingService`、`FaceGroupingService`、`SimilarityService`、`QualityScorer`、`SmartView` |
| ③ 对比与待清理 | `Features/Cleanup` | 滑动/并排对比、缩放焦点保持、一键轮播、空间统计与安全删除 | `CompareView`、`CompareZoomMath`、`ReviewView`、`ReviewStore` |
| ④ 权限处理 | `Features/Permission` | 相册读写权限请求与引导 UI | `PermissionView` |
| 共享基础 | `Core` | 数据模型、照片库服务、快照/统计持久化、分享、UI 组件 | `Models`、`PhotoLibraryService`、`ScanResultsStore`、`CleanupStatsStore`、`ShareService`、`DesignComponents`、`AppViewModel` |

## 命名约定

- **视图**：`XxxView`；**服务**：`XxxService`；**存储**：`XxxStore`；**视图模型**：`XxxViewModel`；**数据模型**：语义化名词（`PhotoItem`、`PhotoGroup`…）。
- 模块内视图/服务按归属放入 `Features/<模块>/`，跨模块复用的基础能力放入 `Core/`。
- 测试：单元测试放 `PhotoTidyTests/`、UI 测试放 `PhotoTidyUITests/`，测试类名统一 `XxxTests`。
