<div align="center">
  <img src="Branding/icon.png" alt="PhotoTidy 拾光图标" width="108" />
  <h1>拾光 · PhotoTidy</h1>
  <p><strong>本地优先的 iOS 照片与视频智能整理工具 —— 把最好的照片留下来</strong></p>
  <p>
    <img src="https://img.shields.io/badge/Platform-iOS%2017.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white" alt="iOS 17+" />
    <img src="https://img.shields.io/badge/SwiftUI-Swift%205-F05138?style=flat-square&logo=swift&logoColor=white" alt="SwiftUI" />
    <img src="https://img.shields.io/badge/On--Device-Vision%20%7C%20Photos-34C759?style=flat-square" alt="On-Device" />
    <img src="https://img.shields.io/badge/Tests-56%20Passed-brightgreen?style=flat-square" alt="56 Tests Passed" />
    <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" />
  </p>
  <p>
    <a href="#功能亮点">功能亮点</a> ·
    <a href="#演示视频">演示视频</a> ·
    <a href="#界面截图">界面截图</a> ·
    <a href="#运行方法">运行方法</a> ·
    <a href="#测试">测试</a> ·
    <a href="#支持与打赏">支持与打赏</a>
  </p>
</div>

<p align="center">
  <img src="docs/media/showcase.png" alt="PhotoTidy 拾光 实机界面预览" width="100%" />
</p>

---

## 简介

手机相册里堆积了大量连拍、相似与重拍的照片和视频，手动一张张筛选既耗时又容易误删。

**拾光（PhotoTidy）** 是一款完全在设备本地运行的原生 SwiftUI 相册整理工具：围绕 **拍摄地点、人物、连拍、相似照片、相似视频** 五大维度自动分组，并提供 **滑动 + 并排双模式对比**、**一键对比轮播**、**缩放焦点保持** 与 **多级防误删机制**，帮你高效挑出最佳画面并安全释放存储空间。

> **隐私承诺**：所有人脸检测与图像相似度分析均通过 Apple **Vision** 框架在设备本地完成，**不上传照片、不依赖 iCloud、无需设备定位权限**。

---

## 演示视频

<p align="center">
  <img src="docs/media/demo.gif" alt="PhotoTidy 演示动图" width="320" />
  <br />
  <sub>图库浏览 → 智能分组（地点足迹 / 相似照片）→ 滑动对比与一键轮播 → 并排挑选 → 待清理与设置</sub>
  <br />
  <a href="docs/media/demo.mp4"><strong>▶ 查看/下载高清 MP4 演示视频（docs/media/demo.mp4）</strong></a>
</p>

---

## 功能亮点

| 模块 | 核心能力 |
| :--- | :--- |
| **图库与智能工作台** | 4 列缩略图预热网格，顶部集成 4 维整理入口与实时进度条；支持悬浮玻璃多选栏（批量加入待清理、分享、写入自定义系统相簿、删除）；退出重开自动恢复上次分组快照，并支持新增媒体增量归类。 |
| **地点足迹** | 直接读取照片内嵌 GPS（无需设备定位权限），按 **0.01°（约 1.1 km）** 去重并持久化缓存；采用 `BigDataCloud → Apple CLGeocoder → OSM Nominatim` 多源反向地理编码链路，支持 **城市 / 区县 / 国家** 粒度秒切与一键同步到系统相簿。 |
| **人物相簿** | 基于 Vision 人脸关键点、拍摄质量评分与扶正裁切后的局部特征指纹，在本地完成跨照片人物身份聚类（同图多人互斥、正面清晰照优先作为锚点）；支持自定义人物重命名（如「妈妈」），并同步至系统相簿。 |
| **相似照片 & 连拍** | 结合 `PHAsset.burstIdentifier` 连拍聚合与 Vision `VNGenerateImageFeaturePrintRequest` 视觉指纹聚类，相似度阈值可在设置中调节（`0.10 – 0.60`）；支持 **多选合并相似分组** 与 **将单张移出分组**。 |
| **相似视频（独立分栏）** | 与相似照片彻底分离，融合视频封面帧特征、拍摄时间间隔、时长与分辨率聚类，识别重复保存或连续重拍的视频，支持卡片内联播放与独立空间预估清理。 |
| **滑动 / 并排对比挑选** | **滑动模式**：左滑删 / 右滑留（相似组右滑可保留当前并删除其余）、上下滑无损浏览、**一键对比播放轮播**、双指捏合 / 双击放大（切图自动保持缩放焦点）；**并排模式**：完整 `aspectFit` 比例不裁切角落，内置 `QualityScorer` 推荐「最佳」。 |
| **待清理与空间成就** | 集中展示相似照片与相似视频的预计可释放空间，支持 **一键清理 / 逐组留最佳 / 手动暂存与随时撤销**；实时持久化统计累计节省空间与等效高清照片数。所有删除均进入系统 **「最近删除」**（30 天内可恢复）。 |

---

## 界面截图

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/media/library.png" alt="图库与智能整理工作台" width="230" /><br />
      <strong>图库与整理工作台</strong><br />
      <sub>4 列预热网格 · 4 维快速扫描</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/media/smart-locations.png" alt="地点足迹" width="230" /><br />
      <strong>地点足迹</strong><br />
      <sub>多源反查 · 封面专辑卡片</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/media/smart-similar.png" alt="相似照片分组" width="230" /><br />
      <strong>相似照片分组</strong><br />
      <sub>拼贴预览 · 支持多选合并</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/media/compare-stack.png" alt="滑动对比与推荐最佳" width="230" /><br />
      <strong>滑动对比模式</strong><br />
      <sub>推荐最佳 · 一键轮播 · 缩放</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/media/compare-grid.png" alt="并排对比模式" width="230" /><br />
      <strong>并排对比模式</strong><br />
      <sub>完整比例不裁切 · 留一删余</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/media/review.png" alt="待清理与空间统计" width="230" /><br />
      <strong>待清理与空间统计</strong><br />
      <sub>预计释放 · 累计节省 · 一键清理</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/media/settings.png" alt="设置页" width="240" /><br />
  <sub>设置页：地点粒度 / 相似度阈值 / 空间成就 / 缓存管理 / 隐私说明</sub>
</p>

> <sub>说明：以上演示图片与视频均使用无个人隐私的合成样图与模拟器自带样片录制。</sub>

---

## 技术栈与隐私

- **界面与架构**：SwiftUI · MVVM（`AppViewModel` 协调各 `Service` 与 `Store`）
- **系统框架**：`Photos` · `Vision` · `CoreLocation` · `AVKit` · `AVFoundation`
- **最低系统要求**：iOS 17.0+
- **权限说明**：
  - `NSPhotoLibraryUsageDescription` / `NSPhotoLibraryAddUsageDescription`：仅用于读取媒体、创建/同步系统相簿及移入系统「最近删除」。
  - **无需定位权限**：地点分组仅读取照片自身内嵌的 GPS EXIF 元数据（反查城市名时会向 `BigDataCloud` / Apple `CLGeocoder` / `OSM Nominatim` 发起经纬度查询，并仅做 0.01° 网格缓存，不上传照片内容）。
- **隐私清单**：内置 [PrivacyInfo.xcprivacy](PhotoTidy/PrivacyInfo.xcprivacy)，声明 `UserDefaults`（`CA92.1`）。

---

## 运行方法

1. 克隆仓库并打开工程：
   ```bash
   git clone https://github.com/666cjs666/PhotoTidy.git
   open PhotoTidy/PhotoTidy.xcodeproj
   ```
2. 使用 **Xcode 16+** 打开后，选中 `PhotoTidy` target → **Signing & Capabilities**，将 **Team** 选择为你自己的 Apple ID / 开发者账号（如需在免费账号上安装真机且遇到 Bundle ID 占用，可修改为自己的唯一标识）。
3. 选择一台 **iOS 17+ 模拟器** 或真机，点击运行（`⌘R`）。
4. 首次启动授予相册访问权限即可使用。

> 免费个人 Apple ID 签名的真机应用有效期为 7 天，到期后用 Xcode 重新运行覆盖安装即可续期（本地数据与统计会保留）。

---

## 测试

项目内置 **8 个单元测试文件（55 条用例）** 与 **1 个 UI 测试文件（1 条用例）**，共 **56 条测试**，并配置共享 Scheme。

| 测试文件 | 覆盖内容 | 用例数 |
| :--- | :--- | :---: |
| `CleanupStatsAndIncrementalTests.swift` | 空间统计持久化、格式化、增量分组与恢复 | 16 |
| `ReviewStoreTests.swift` | 待清理队列（标记/覆盖/撤销/清空/持久化） | 9 |
| `ModelsTests.swift` | 分组枚举、分组结构与编解码 | 7 |
| `LocationGroupingTests.swift` | 坐标网格化、地点聚合、多粒度切换与合并 | 6 |
| `QualityScorerTests.swift` | 质量打分（分辨率/收藏/人脸加权/边界） | 6 |
| `CompareZoomMathTests.swift` | 缩放边界钳制、双击放大与切图焦点映射 | 5 |
| `FaceGroupingTests.swift` | 人物聚类合并、重命名与编号递增 | 3 |
| `ScanResultsStoreTests.swift` | 分组快照保存、读取与清理 | 3 |
| `PhotoTidyUITests.swift` | 四大 Tab 存在与切换、权限弹窗处理 | 1 |

命令行运行测试：

```bash
xcodebuild test \
  -project PhotoTidy.xcodeproj \
  -scheme PhotoTidy \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

> 已在 **iPhone 18 Pro 模拟器（iOS 27.2）** 实测：**56 / 56 全部通过**（0 失败，0 跳过）。

---

## 文档

- 工程目录与模块说明：[PROJECT_STRUCTURE.md](PROJECT_STRUCTURE.md)
- 初始设计文档：[DESIGN.md](DESIGN.md)

---

## 支持与打赏

如果 **拾光（PhotoTidy）** 帮你省下了时间和手机空间，欢迎请作者喝杯咖啡 ☕

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/sponsor/wechat.jpg" alt="微信支付打赏码" width="260" /><br />
      <strong>微信支付</strong>
    </td>
    <td align="center" width="50%">
      <img src="docs/sponsor/alipay.jpg" alt="支付宝打赏码" width="260" /><br />
      <strong>支付宝</strong>
    </td>
  </tr>
</table>

感谢每一份支持与鼓励，也欢迎 **Star ⭐**、提 **Issue** 或 **PR**！

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
