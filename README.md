# V2bX
A V2board node server based on Xray-Core.

一个基于Xray的V2board节点服务端，支持V2ay,Trojan,Shadowsocks协议

Find the source code here: [InazumaV/V2bX](https://github.com/InazumaV/V2bX)

如对脚本不放心，可使用此沙箱先测一遍再使用：https://killercoda.com/playgrounds/scenario/ubuntu

# 详细使用教程

[教程](https://v2bx.v-50.me)

# 一键安装

```bash
curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/install.sh | tr -d '\r' | bash
```

# 一键修改面板 API 地址（旧节点无需重装）

```bash
# 直接指定新地址（自动补全 https://，自动备份、加固并重启 V2bX）
curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/setapi.sh | tr -d '\r' | bash -s -- https://api.example.com

# 或交互式输入
curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/setapi.sh | tr -d '\r' | bash

# 已升级管理脚本的机器也可直接运行
V2bX setapi https://api.example.com
```
