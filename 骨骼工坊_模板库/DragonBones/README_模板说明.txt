骨骼工坊 · DragonBones 动作模板说明
====================================

这个文件夹是可直接在「骨骼工坊 → DB 导入」里使用的模板副本。
它不是完整的参考仓库，也不需要安装 Node.js 或上游参考工程。

一、当前已验证模板
------------------
文件名：male.json（注意：不是所有 DragonBones 导出都叫 *_ske.json；本文件内容是标准骨骼动画 JSON）
格式：DragonBones 5.5 JSON
骨架：male
骨架总数：1；源骨：66 根；动画：12 个；armature 帧率：30 fps
字节数：1,847,621
SHA-256：D88B3BD9D88A8AB3B384E3DFFAB6F327E18D38BC8A12F16B5A5E9D3947BE2DAB

12 个动作（导入面板下拉可选）：
  Idle_A、Walk、Jog、Sprint、Jump_air、Sword_Attack、Punch_Jab、Dance_Simple、
  Roll、Zombie_Walk、Pistol_Shoot、Crouch_Walk

二、来源与许可（据参考仓库文档核对）
------------------------------------
导出文件由上游 bonebake-2d 的零依赖 Node.js 示例按其 README 流程实际导出得到。
本仓库只保留导出的 JSON 数据；没有把 bonebake-2d 的 Node.js 代码集成进 Godot，
也未再分发上游参考仓库的源码。

参考仓库：bonebake-2d（3D → 2D 骨骼动画，导出 DragonBones 5.5）
  代码许可：MIT，Copyright (c) 2026 3D → 2D Bone Animation contributors。
  动画、3D 模型、骨架来自 Mesh2Motion 的 human-base-animations.glb；
  Mesh2Motion 代码为 MIT，3D 模型、骨架与动画为 CC0。
  上游：https://github.com/Mesh2Motion/mesh2motion-app
  参考仓库说明只保留代码、CC0 动画模型与模板文档，不把 UI/AI 图片纳入仓库。
  打包/分发时保留此许可说明；更完整的来源、许可证与改写范围见仓库根目录
  THIRD_PARTY_NOTICES.md。

三、怎么用
----------
1. 骨骼工坊打开并保存你的角色工程（需要有可映射的骨名与动画、导出能力）。
2. 顶部点「DB 导入」→「选择 DragonBones *_ske.json…」→ 选本目录的 male.json。
3. 在「默认人形映射」检查目标骨。默认只映射 14 个核心骨，手指、叶骨、翅膀等不映射。
   需要异形骨架适配时，可以载入/保存「人形映射」文件夹里的预设，或在每行下拉手动改。
4. 选源动画（例如 Idle_A），点「导入为可编辑新动作」。导入后会切到「动作与事件」面板，
   可拖时间轴逐帧预览，再调关键帧/曲线、修穿帮。

四、已知边界（不要把它当万能重定向）
------------------------------------
• 这是“局部旋转增量 → 当前工坊骨”的舞蹈式动作迁移，不是等价骨骼长度、等价 rest 姿态的重定向。
  源模板 rest 与 Q 版角色 rest 不同，大角度动作可能夸张、穿插或露缝；例如 Q 版上的
  Sword_Attack 幅度很大、部分帧会超出角色画布，属于已知预览边界，不是骨骼工坊导出丢帧。
• 默认不导入手指/叶骨/翅膀/weapon/cloak 动画；武器跟手刚性、披风走已有软链/物理，由当前工坊工程负责。
• 根骨位移按目标根骨长度 / 源根骨长度缩放；本样例来源 pelvis 骨长 31.20 px、工坊胯骨长 62.65 px，
  缩放约 ×2.008。非根骨的 translate 不写入（只保留局部旋转，位移由 FK 推出）。
• 更细的映射、根位移比例、预览修复与限制见仓库 docs\骨骼工坊完整使用教程.md、
  docs\最终验收记录.md 与 THIRD_PARTY_NOTICES.md。

五、其他骨架（后续入库）
------------------------
当前此目录只收录经实测可导入的 male.json。以后若加入其他经验证的 *_ske.json / DragonBones 5.5 模板，
请把文件直接放本目录，并在根目录「说明.md」的来源表登记：文件名、骨架名、骨数、动作列表、
来源说明、许可、SHA-256 与验证结果。不要保留未验证的临时 JSON 或重复副本。
