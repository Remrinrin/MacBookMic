<p align="center"><img src="Assets/AppIcon.png" width="128" alt="MacBook Mic"></p>

# MacBook Mic

Use your MacBook as a push-to-talk microphone for another Mac over a local network. Hold **Control + Shift + Space** on the receiving Mac. Requires macOS 13+ and a separate copy of [Loopback](https://rogueamoeba.com/loopback/) on the receiver.

[下载 MacBookMic.zip](https://github.com/Remrinrin/MacBookMic/releases/latest/download/MacBookMic.zip) · [MIT 许可证](LICENSE)

下载后解压，在两台 Mac 上打开同一款应用。下文的 `dist/` 路径适用于自行编译的版本。接收端依赖另行安装的 Loopback，发布包不包含该软件。

Mac mini 按住 **Control + Shift + 空格**，让开盖的 MacBook 通过局域网共享内建麦克风。Mac mini 将声音送到 Loopback 的 `MacBook Mic` 虚拟设备，识别文字由 macOS 听写或 Codex 完成。工具不会模拟键盘输入或自动提交指令。

## 第一次使用

两台机器都需要 macOS 13 或更高版本，接入可相互访问的同一局域网。MacBook 端无需安装 Loopback。

1. 在 Mac mini 的 Loopback 中创建一个名为 `MacBook Mic` 的虚拟设备。保留默认 Pass-Thru 至输出通道 1 和 2，不加 Monitor。已有该设备就跳过。
2. Mac mini 打开 `dist/MacBook Mic.app`，首次选「Mac mini · 接收」。已经运行时，在菜单栏找麦克风图标。断开时图标带斜线。
3. 将 `dist/MacBookMic.zip` 通过隔空投送或自己的文件共享复制到 MacBook，解压，将应用移到准备长期存放的位置再打开。选择「MacBook · 发送」。
4. 在 Mac mini 菜单栏点击麦克风图标，选「复制配对码」。通过通用剪贴板等可信方式粘贴到 MacBook 的配对框，点击「配对并允许按需收音」。配对码等同于收音权限，不要发到聊天或公共位置。复制后应用会在 90 秒后清理未改变的本机剪贴板，配对码本身不会因此失效。
5. 两台 Mac 如有提示，允许应用访问本地网络。只有 MacBook 发送端需要授予麦克风权限。等待菜单提示「已连接」。两端重开应用会自动尝试重连，未配置登录启动。

## 给 Codex 下指令

- **推荐用系统听写。** 在 Mac mini 的「系统设置 → 键盘 → 听写」开启中文普通话，麦克风来源选 `MacBook Mic`。记下系统听写的快捷键。这样可以保留其他软件使用的默认输入。
- 点进 Codex 输入框，先启动听写，再按住 **⌃⇧空格**。等接收端菜单栏从「连接中」变成「收音中」再说话。说完稍停，松开停麦，结束听写，核对文字后发送。
- 也可以使用 Codex 自带语音输入。如果应用有独立输入选择，选 `MacBook Mic`。若它只使用系统默认麦克风，需要先在「系统设置 → 声音 → 输入」临时选该设备。收音快捷键本身不会点击 Codex 的语音按钮。
- 第一次可在「系统设置 → 声音 → 输入」选择该设备，一边按键说话一边看输入电平，测试后恢复原输入。发送端应只在按住期间显示「共享中」。

## 暂停与排查

- **连接不上**　确认两台 Mac 的应用都在运行且没有暂停，在「隐私与安全性 → 本地网络」检查权限。避免使用隔离设备的访客网络，检查 VPN 是否允许局域网和 Bonjour。使用动态端口，不需要在路由器向公网转发。
- **按下没声音**　查看接收端菜单是否提示快捷键冲突或缺少直通设备。检查 Loopback 设备名、Pass-Thru、通道路由和静音，确认 MacBook 开盖、唤醒并已授权麦克风。出现超时后松开重按。
- **临时关闭**　任一端选「暂停并断开」。暂停只对当前运行有效。长期停用可退出应用或解除配对。要撤销旧配对码，在接收端解除配对并重新设置，再在发送端解除旧配对并输入新码。
- **分发限制**　构建产物使用本机临时签名，未经 Apple 公证。若另一台电脑不允许运行，可把源码包复制过去，在安装了 Apple Command Line Tools 的 MacBook 上运行 `./build.sh` 本地构建。不要关闭系统安全保护。重新构建后系统可能重新询问钥匙串、网络或麦克风权限。

## 实现与验证

Swift、AppKit、Network.framework 和 AudioQueue，无第三方运行库。通过 Bonjour `_maclabmic._tcp` 发现接收端，配对双方用钥匙串保存的随机 32 字节预共享密钥建立 TLS 连接。音频为单声道 48 kHz、16 位 PCM，应用不写入录音文件。接收端只绑定指定的 Rogue Amoeba 虚拟设备，不回退到扬声器。按住期间每 250 毫秒续期，发送端超过 1.2 秒未续期停止收音，单次最多 60 秒。断开后不自动恢复上一次收音。

在本目录运行以下脚本。

```sh
./build.sh                 # 通用应用和传输用 ZIP
./test.sh                  # 解析、配对码、超时、缓冲及设备选择
./test.sh --network        # 加入本机 TLS 正确和错误配对测试
./test.sh --loopback       # 加入虚拟设备合成音及同机双端 Bonjour 联调
```

完整联调依赖已配置的 Loopback 设备，会短暂发布测试服务、向该设备写入合成声音。测试注入模拟麦克风，不读取物理麦克风。跨机收音、实际快捷键及中文转写仍需使用真实 MacBook 和 Codex 验证。

## 图标与许可

源码与原创图标按 [MIT](LICENSE) 授权。构建应用直接使用仓库内的 ICNS。如需从 SVG 重新生成，在安装 librsvg 后执行 `./generate-icon.sh`。
