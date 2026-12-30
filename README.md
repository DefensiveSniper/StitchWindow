<div align="center">
  <img src="docs/media/banner.svg" width="100%" alt="StitchWindow · 把常用应用缝进同一个窗口" />
  <p><a href="https://defensivesniper.github.io/StitchWindow/">产品站点</a> · <a href="#安装">安装</a> · <a href="#使用">使用</a> · <a href="#已知限制">已知限制</a> · <a href="#从源码构建">从源码构建</a></p>
</div>

**StitchWindow** 把常用的 Mac 应用放进同一个窗口，点侧栏图标就能原地切换。

![点击侧栏图标，在微信、钉钉、ChatGPT、飞书、QQ 和 Claude 之间切换](docs/media/switch.webp)

<table>
  <tr>
    <td width="50%"><img src="docs/media/add.webp" alt="点击添加按钮，选中应用后图标飞入侧栏" /><br /><b>添加应用</b>：点「+」，选一个正在运行的应用</td>
    <td width="50%"><img src="docs/media/detach.webp" alt="把飞书从侧栏拖到桌面，再拖回侧栏的第二个位置" /><br /><b>并排查看</b>：开启台前调度后，把图标拖到桌面，用完拖回侧栏，放在第几个都行</td>
  </tr>
  <tr>
    <td><img src="docs/media/resize.webp" alt="拖动窗口右下角改变大小" /><br /><b>统一大小</b>：调整一次，切到其他应用也沿用</td>
    <td><img src="docs/media/zoom.webp" alt="双击标题栏放大，切换应用后再双击还原" /><br /><b>放大和还原</b>：双击标题栏，切换应用后也能还原</td>
  </tr>
</table>

<sub>动画按实际操作编排，应用界面为示意，内容均为虚构。应用名称和图标归各自所有者。</sub>

## 安装

需要 macOS 13 或更高版本，支持 Apple 芯片和 Intel Mac。

1. 从 [Releases](../../releases) 下载 DMG，把 StitchWindow 拖进「应用程序」。
2. 打开应用。安装包没有经过 Apple 公证，如果被拦截，到「系统设置 → 隐私与安全性」点「仍要打开」。
3. 第一次打开时，可以先用几个练习窗口把常用操作走一遍，也可以跳过。
4. 按提示授予「辅助功能」权限，然后点侧栏的「+」添加应用。

## 使用

| 想做什么 | 怎么做 |
| --- | --- |
| 切换应用 | 点侧栏图标，或按 <kbd>⌘</kbd> <kbd>⌥</kbd> <kbd>1</kbd> 到 <kbd>0</kbd>，对应侧栏前十个应用 |
| 切换同一应用的窗口 | 图标右侧的圆点表示打开了几扇窗口。悬停图标，在列表里点窗口标题；或者再点一次图标、再按一次快捷键，换到下一扇。应用新开的普通窗口会直接收进来，关掉后回到上一扇 |
| 调整顺序 | 上下拖动图标 |
| 收起或关闭 | 用应用自己的红绿灯。开启台前调度时，黄色按钮把 StitchWindow 和应用一起收进缩略图；红色按钮关掉当前应用，换成侧栏里的下一个 |
| 移除应用 | 右键图标，选「从窗口中移除」 |
| 修改快捷键、外观 | 点侧栏底部的齿轮 |

开启台前调度后，还可以把窗口或左侧缩略图拖到侧栏上，松手就插在让出的位置；在侧栏旁停一下，也可以拖进翻出的口袋，排到末尾。把图标拖到桌面或左侧缩略图区可以分离。

## 已知限制

- 应用进入全屏时，侧栏会收起。
- [拖动时的窗口同步](docs/Benchmarks.md#拖动时的窗口同步)使用了 macOS 的内部接口，系统更新可能影响跟随速度。拖动侧栏空白处时，如果应用响应慢，整组窗口可能会落后于指针。
- 台前调度的自动合组依赖 macOS 的内部结构，系统更新后可能失效。没有合组成功时，把窗口拖到侧栏即可。

## 权限与隐私

StitchWindow 只需要「辅助功能」权限，用来移动和切换窗口，并监听鼠标左键来识别标题栏双击和窗口拖放。它不读取其他应用的内存、文件或窗口画面，不需要屏幕录制权限。窗口标题只用来在侧栏列出同一应用的多扇窗口，不保存，也不发送。退出时会恢复被它隐藏的应用。

唯一的联网用途是检查更新：启动时和之后每天向 GitHub 查询一次最新版本，不发送使用数据，确认更新后才会下载安装包。可以在设置里关闭「自动检查更新」。

## 从源码构建

使用 Swift 和 AppKit 编写，需要 Xcode 命令行工具。

```bash
swift test
scripts/package.sh
```

产物在 `dist/`。默认是临时签名，重新构建后要再次授予权限；用 `SIGN_IDENTITY` 指定自己的证书可以避免。

实现细节见[台前调度分组与恢复](docs/StageManager.md)和[响应时间](docs/Benchmarks.md)。

## 许可和友情链接

本项目采用 [MIT 许可证](LICENSE)。

- [Focus Window](https://github.com/Oct1AtJoe/FocusWindow)：StitchWindow 产品形态的灵感来源。
- [LINUX DO](https://linux.do/)
