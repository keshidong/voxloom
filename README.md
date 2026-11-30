# 小声哔哔（Voxloom）

**离线听写 · 数据留在本机 · 无遥测**

简体中文 · [English](README.en.md)

小声哔哔是为 Apple Silicon Mac 开发的中英文语音输入 App。按住快捷键说话，松开后转写并插入目标输入框。

下载所需模型后，听写、音频复核和人声分离都可离线运行。录音、转写文本和复核用到的窗口上下文均在本机处理。

## 安装

从 GitHub Releases 下载 `Voxloom-release-arm64.dmg`，打开后将 App 拖入「应用程序」。需要 macOS 14 或更新版本。[下载安装包](https://github.com/keshidong/voxloom/releases/latest)

### 首次授权

https://github.com/user-attachments/assets/ba8e347f-90a5-4c69-8527-2a99a8ff8b53

[下载授权与听写演示（27 秒，MP4）](docs/media/voxloom-onboarding.mp4?raw=true)

<img src="docs/images/voxloom-permission-guide.png" width="380" alt="Voxloom 的新版授权引导，包含辅助功能和麦克风卡片">

点语音条的「启用辅助功能」打开引导。两项权限可以按任意顺序开启。

只在 Voxloom 内听写时，可以按住语音条的声波，或在 Voxloom 窗口有焦点时按住 **Fn**。首次点击声波或按下快捷键会弹出麦克风授权，允许后再次按住即可录音。转录结果留在草稿中。全局快捷键和跨 App 插入使用辅助功能权限。

1. **辅助功能**。点「打开系统设置」，把引导里的「辅助功能」卡片拖进系统设置的辅助功能列表，再开启 Voxloom 的开关。
2. **麦克风**。在「麦克风」卡片点「授权」，再在 macOS 提示中点「允许」。模型就绪后即可听写。

视频音频节选自 Google FLEURS 真人录音，做了剪切和音量调整。[录音来源](https://huggingface.co/datasets/google/fleurs) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)

### 更新后重新授权

当前构建使用 ad hoc 签名，未经 Apple 公证。升级后，如果辅助功能列表显示已开启却无法使用，请用 **−** 删除旧条目，再拖入新版引导的「辅助功能」卡片并打开开关。引导中的「拖入没反应？」也有这组步骤。

## 听写

| 操作 | 用法 |
| --- | --- |
| 直接输入 | 将光标放在目标输入位置。按下 **Fn** 开始录音，松开后会再收音约 150 毫秒，保留句尾。如果原输入框或文档画布仍在焦点，App 会发送粘贴请求。 |
| 先编辑再插入 | 录音时按住 **Fn** 并按 **E**，松开后编辑草稿。在草稿窗按 **Enter** 插入，按 **Shift+Enter** 换行。 |
| 取消本轮 | 录音时按住 **Fn** 并按 **Esc**。 |

也可以按住语音条左侧的波形按钮录音。目标无法确认时，结果保留在草稿中，可编辑、复制或手动插入。草稿收起成一行后，如果仍在原输入位置且没有其他键鼠操作，可以按 **Enter** 插入。每轮最长 60 秒。按住说话键可在设置中更改。

## 模型与隐私

- **转写**使用本地 Qwen3-ASR 1.7B（4-bit）。支持中文、英文、自动语言识别和词汇提示。旧版选用 Whisper 时，升级后会切换到 Qwen3-ASR。 多个词汇提示可用中文或英文逗号分隔，例如「飞书文档，Core Audio，Voxloom」。
- 在设置中可按需下载并选择 Qwen3-ASR 1.7B 8-bit（约 2.47 GB）。下载期间可以继续使用已就绪的模型，切回其他选项也会继续下载，可通过进度旁的关闭图标取消。
- 还可选用 FireRedASR2-AED（实验，约 4.57 GB）。模型自动识别语种，原始输出省略标点，转写阶段不使用词汇提示。启用 Omni 时，词汇仍可用于复核。 [本机评测](docs/reports/fireredasr2-aed-2026-11-27.md)
- **音频复核**默认关闭。提供 Qwen3-Omni 的版本可在设置中启用，下载约 19.9 GB。复核结合录音、初稿和目标窗口中最多 300 个清理后的词汇。 Omni 默认使用 GPU。

在 M2 Pro 上的历史采样中，App 与已加载的 Qwen ASR 合计约占用 1.92 GiB 内存。Omni 的资源占用待独立测量。

## 从源码构建

需要 Apple Silicon、Swift 6 和 Python 3。以下命令生成 `Voxloom.app`，模型由 App 按需下载。

```bash
bash scripts/prepare-app.sh --runtime-only
python3 scripts/package-app.py --external-models
```

[测试与复现](docs/testing.md) · [第三方模型与依赖](docs/third-party.md) · [开发规范](AGENTS.md) · [DMG 发布流程](.github/workflows/package-dmg.yml)
