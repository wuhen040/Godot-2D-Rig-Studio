# 第三方组件、参考项目与素材声明

本文件随骨骼工坊 v2.4.1 开源发布一并提供。它区分三类内容：

1. 本项目原创并以 MIT 授权的代码、文档与映射数据；
2. 开发时查阅的开源参考项目，以及本仓库实际保留的第三方动作模板与许可；
3. 关于角色美术、示例工程和界面截图的发布范围。

骨骼工坊自身原创的 GDScript、界面、导出运行时、映射预设与文档采用 MIT License，全文见仓库根目录 `LICENSE`。本次公开仓库不附带原始角色美术素材或示例工程；`docs/` 中仅保留两张功能展示截图，其角色素材权利范围详见第 4 节。

## 1. 开发参考项目（本仓库不包含其代码或资源）

### 1.1 Rigby2D

- 项目：**Rigby2D**，开源 2D 骨骼动画编辑器/运行时。
- 上游源码：<https://github.com/jaisurya-dev-art/rigby2d>。
- 许可证：**MIT OR Apache-2.0**（上游同时提供 `LICENSE-MIT` 与 `LICENSE-APACHE`；`LICENSE-MIT` 的版权行为 `Copyright (c) 2026 jaisurya-dev-art`）。
- 与本项目的关系：**研究参考，不是复制来源**。骨骼工坊在需求分析和产品形态阶段参考了 Rigby2D 的骨骼编辑、蒙皮、动画编辑等交互思路；最终版是独立的 Godot/GDScript 实现。本仓库不包含 Rigby2D 的 JavaScript/Rust/Godot 插件源码、网页编辑器、素材、运行时或文档，也没有修改或再分发 Rigby2D 本体。Rigby2D 的许可不改变骨骼工坊原创代码的 MIT 许可。

### 1.2 2DAutoRigger

- 项目：**2DAutoRigger**（Automatic 2D character segmentation, slicing, and rigging）。
- 上游源码：<https://github.com/matbn/2DAutoRigger>。
- 许可证：核心为 **Apache License 2.0**；上游 `NOTICE` 的版权行为 `2DAutoRigger — Copyright 2026 The 2DAutoRigger contributors`。上游自带的后端插件/模型/权重有各自许可，不都属于 Apache-2.0。
- 与本项目的关系：**研究参考，不是复制来源**。骨骼工坊只参考了自动部件识别、关节估计和蒙皮编辑思路；最终绑定、权重与导出为自研 GDScript。本仓库不包含 2DAutoRigger 的 Python 核心、分割/姿态/补画等插件、模型权重、浏览器编辑器、素材或 `NOTICE` 之外的代码，也不安装这些后端。没有将 2DAutoRigger 的 Python 实现集成进 Godot。

> Rigby2D 与 2DAutoRigger 仅作为技术调研参考列名致谢；本项目的 MIT 许可与它们的许可彼此独立。若未来贡献者直接改写或复制其代码/资源，必须另行保留相应版权与许可文本并更新本声明。

## 2. 随附的 DragonBones 动作模板

### 2.1 来源与许可

随附文件：`骨骼工坊_模板库/DragonBones/male.json`

- 字节数：1,847,621。
- SHA-256：`D88B3BD9D88A8AB3B384E3DFFAB6F327E18D38BC8A12F16B5A5E9D3947BE2DAB`。
- 格式：DragonBones 5.5 JSON；1 副骨架（`male`）、66 根源骨、12 个动画、armature fps 30。
- 生成链：在开发环境实际按 **bonebake-2d** 零依赖 Node.js demo 的 README 流程运行并导出，保留的是**导出 JSON 数据**，不是该仓库本身。
- **bonebake-2d**：3D → 2D 骨骼动画原型/示例；参考仓库的代码许可为 **MIT**，`Copyright (c) 2026 3D → 2D Bone Animation contributors`。bonebake-2d 的示例 README/许可未在本次输出中重新打包。
- 动作、模型与骨架：来自 **Mesh2Motion** 的 `human-base-animations.glb`。上游地址 <https://github.com/Mesh2Motion/mesh2motion-app>；Mesh2Motion 代码为 MIT，其 3D 模型、骨架与动画为 **CC0 1.0**。上游明确未使用 CMU/mocap 数据。本模板的 12 个动作名请见 `骨骼工坊_模板库/说明.md`。
- 本项目**不包含** bonebake-2d 的 Node.js/生成脚本、网页、字体、UI 图片或生成式 AI 图片，也不分发参考仓库；只保留经实跑导出的 JSON 数据与独立编写的导入器。

### 2.2 借鉴范围

骨骼工坊的 `scripts/dragonbones_importer.gd` 是独立编写的 GDScript DragonBones 5.5 JSON 读取/采样/映射实现。它参考了 DragonBones 的公开数据格式（骨骼树、rest transform、局部旋转/平移轨）及 **bonebake-2d `bonemap.mjs`** 的人形骨名映射思路；没有复制或执行 Node.js 代码，也没有打包 PixiJS/DragonBones 运行时。未集成其 UI、导出器或任何生成式图片流程。

### 2.3 bonebake-2d 代码许可全文（供生成来源追溯）

```text
MIT License

Copyright (c) 2026 3D → 2D Bone Animation contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Mesh2Motion 的 3D 模型、骨架与动画按 CC0 1.0 公有领域贡献处理；其代码 MIT 不因本数据使用而被本仓库再分发。DragonBones 是原权利人的项目/商标，本工具只读取其文档化 JSON 导出格式，不包含 DragonBones 编辑器或运行时本体。

## 3. 运行环境：Godot Engine

- 项目：**Godot Engine** — <https://godotengine.org/>；源码与许可：<https://github.com/godotengine/godot>。
- 许可证：**MIT License**，`Copyright (c) 2014-present Godot Engine contributors.`，`Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.`。
- 与本仓库的关系：骨骼工坊是运行在 Godot 4 上的独立项目，**本 Git 仓库不包含 Godot 可执行文件或其源码**。若 Releases 另外提供 Windows 运行包，其中按官方原样附带的 Godot 4.8 stable 二进制仍受其 MIT 许可及内部第三方库许可约束；发布该运行包时应同时附上引擎的 `COPYRIGHT.txt`/第三方许可或官方许可链接。编辑器目标版本为 Godot 4.8 stable（GL Compatibility）。

```text
Godot Engine MIT License

Copyright (c) 2014-present Godot Engine contributors.
Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 4. 项目文档与角色美术范围

- **公开仓库不包含可再分发的原始角色美术素材或示例工程。** 本仓库不含 `_exports/`、示例 `.rig.json` / `.rig.bip`、保存工程、导出工程或 Godot 可执行文件。`docs/` 仅保留两张实际界面截图 `preview_binding_layout.png` 与 `preview_dragonbones_import.png`，用于展示软件功能，不是最终美术展示；截图中出现的角色素材版权归原作者/项目所有，不属于本仓库 MIT 授权范围，请勿脱离功能展示用途单独转载或商用。
- 原创的 `README.md`、`docs/骨骼工坊完整使用教程.md`、`docs/最终验收记录.md`、界面、GDScript 与映射预设按 **MIT License** 授权（在权利范围内）。验收记录属于内部验证的历史事实记录，其中提到的角色样稿、样例导出物和未随仓库分发的截图不属于本仓库的分发范围；两张实际预览图的素材权利范围如上一项所述。
- 模板库中 `人形映射/*.json` 为目标骨名映射预设，由本项目制作，采用 MIT License，不含第三方代码或美术。
- 公开或对外分发前，请由发布者确认截图中角色设计、绘制素材及肖像/商标等权利允许用于本仓库的公开复制与展示；如未获确认，请移除 `docs/` 中两张预览图及 README 相关图片引用。今后若在仓库、教程或 Release 中添加其他截图、演示 GIF、示例角色或示例工程，也应先确认授权范围并在文档中注明；未获确认的素材不要加入发布目录。
- 唯一保留的展示数据是第 2 节的第三方动作模板 `骨骼工坊_模板库/DragonBones/male.json`（不含模型贴图或角色美术），其来源与许可见上文；模板库其余文档由本项目整理。
