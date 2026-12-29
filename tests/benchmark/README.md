# Mac 文字滚动对照

在项目根目录运行。仅使用合成的中文和英文文字页，不访问桌面、剪贴板或网络。

```sh
mkdir -p build/test build/swift-cache
swiftc -parse-as-library -O -module-cache-path build/swift-cache \
  tests/benchmark/YUV.swift tests/benchmark/Codec.swift -o build/test/codecs
build/test/codecs
```

两组都请求硬件编解码、3456 × 2234、60 fps 时间戳和 13.5 Mbps 平均码率。每帧向上平移 8 像素，串行编码、排空再解码。只对比两边都成功解码 72 帧的结果。输出包含总字节、平均编码和解码毫秒数，以及跳过头五帧后文字附近采样点的亮度平均绝对误差（MAE，越小越好）。

这是短片段对照。首帧、码率收敛、机器负载和芯片都可能影响结果。串行耗时不能直接换算成 PalmDeck 双帧并行时的帧率。MAE 也不能代替实际阅读体验。产品视频协议仍使用 H.264 和 JPEG。
