> 历史实现，仅适用于 1.1.0 之前的版本。新版改用 Apple 系统手写识别，不再加载这两份权重。

# 0.6 本地笔迹融合

在本机识别中选择“笔迹融合”后，首次搜索、套索转文字或重建索引时按需下载。复用 PP-OCRv6 Small 的字典、检测器和识别器，另需 1,384,031 字节。未开启本机识别时不发起模型下载。Apple Vision 模式无须这两份文件。

## 识别与纠错

- 按行处理 PencilKit 原始笔画中心线，应用笔画自身的几何变换。按水平间隔拆字，中文字形部件分离时参考图像识别的字符数。含擦除蒙版、超长笔画、过大笔组等情况保留原图像识别路径。页内手写批注与主画板使用相同流程。
- 汉字分支学习 9,574 个按笔顺排列的原型。每笔等弧长取 4 个二维点，保留笔画分界和顺序，对整体做平移和尺度归一化。每类原型由原始笔形和 12 个扰动笔形的中心加权产生，坐标量化为 8 位。按笔画数分桶后，使用 Accelerate 计算距离。此分支利用笔顺，训练源没有真实书写时间。
- 字母、数字和符号分支取 24 个等弧长位置，输入为各位置的横纵坐标、相对采样时间相对匀速的偏差及笔画数。计时只累计落笔区间并为提笔加短间隔。训练时以等时采集的原始采样序号估算进度，推理时读取 PencilKit 的 timeOffset。网络结构为 73 → 96 个 ReLU 单元 → 86 类。共 24,478 个训练样例，含空间与时间特征扰动，Adam 优化固定 80 轮。训练达到轮数上限时尚未满足收敛判据。
- 自动模式保留图像识别的高置信结果与空格，低置信度时参考时序候选。用不同分支的候选补充本机近似搜索。用户可在套索识别里切换汉字、字母、数学模式，查看逐行候选并自行修改。数学模式识别线性符号，未实现分式、矩阵或上下标的二维公式解析。
- 设置中的自动学习默认开启。提交自由笔迹后，端侧从过去的笔画学习 24 个路径位置的相对时间均值，累计满 8 笔后用于时间特征校准，最多扣除 0.04 的偏差，64 笔后转为指数移动平均。这一步不触发模型下载，也不保存单笔轨迹。
- 笔迹融合中，图像分支与时序分支首选一致且各自得分至少为 0.96 和 0.90 时，或用户确认复制、插入且字数与笔形对齐时，可自动学习归一化笔形和单字标签。每个空间最多保留 256 个自动样本，最近邻仅在后续图像候选缺失或低置信时介入。用户手动“记住修正”的 96 个改字有更高优先级，既有自动样本不会覆盖这些修正。关闭开关后停止自动学习，已有记录仍可用。
- 依据本机空间分别存放数据，文件受 iOS 数据保护并排除备份，不存原始坐标、时间戳、画板 ID 或查询内容。用户可在设置中清空当前空间的自动样本、节奏统计和手动改字。无远程训练和样本上传。以上效果验证的是学习与推理路径，尚未测量长期个性化识别率。

## 归属及分发

1. [Make Me a Hanzi](https://github.com/skishore/makemeahanzi/blob/bddc96d41bef78427ed0e034e9f7e31d71fd1b92/COPYING) 的 graphics.txt 源自 Arphic PL KaitiM GB 与 Arphic PL UKai。Copyright (C) 1999 Arphic Technology Co., Ltd. 按 Arphic Public License 提供。2026-12-13 将笔画中线转换为有序原型并量化。独立数据文件 [hanzi-v1.mwt](https://miles.bar/write/search-v1/hanzi-v1.mwt) 可公开下载、复制和修改，内含变更声明及完整许可证。分发时保留未改动的 [ARPHICPL.TXT](https://miles.bar/write/search-v1/ARPHICPL.TXT)。没有使用该项目的 dictionary.txt。
2. [notation-v1.mwt](https://miles.bar/write/search-v1/notation-v1.mwt) 的真实训练轨迹来自 UCI。E. Alpaydin 与 F. Alimoglu 的 [Pen-Based Recognition of Handwritten Digits](https://doi.org/10.24432/C5MG6K)，Ben Williams 的 [Character Trajectories](https://doi.org/10.24432/C58G7V)，均为 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。2026-12-13 还原坐标、重采样、增强并训练神经分类器。另为 26 个大写字母、其余 6 个小写字母和 24 个数学符号手工定义训练轨迹。
3. [Tegaki/Tomoe](https://github.com/tegaki/tegaki/tree/7a74e442c4130cccc226a7e7c2b683ac94c0cccb/tegaki-models/data) 只用于外部评估。测试样本不写入权重或仓库。tegaki.tsv 仅列出该版本 53 个带时间戳的繁体与部件单字 XML 路径及 Git 对象 ID。复现时自行从公开上游获取并校验。

## 留出评估

以下结果测量单字时序分支，候选范围包含所有该分支的类别。没有使用测试标签限制候选。所有样例都已按字切分，数据不包含整页版面、连写和实际 OCR 混合决策。数学符号与大写字母只验证了若干人工输入，尚无独立真实测试集。

| 输入 | 留出方式 | 首选命中 | 前三命中 |
| --- | --- | ---: | ---: |
| PenDigits 原始数字 | 30 人训练，另 14 人测试 | 3,405/3,498 | 3,472/3,498 |
| Character Trajectories 20 个小写字母 | 同一作者每 5 条完整轨迹留出 1 条 | 520/572 | 565/572 |
| Tomoe 简体模板 | 旁源 6,763 个字，含笔画数不匹配的 113 个 | 5,818/6,763 | 6,149/6,763 |
| Tegaki 繁体与部件 | 全部 53 个带时间戳 XML，其中 34 个在字表，31 个笔画数一致 | 29/53 | 31/53 |

Tomoe 是字典模板，不能代替真实手写。Tegaki 可识别字表内的 34 条轨迹有 29 条首选正确，样本很少，原型按相同笔画数匹配，对跨笔连写和不同笔顺敏感。脚本另输出仅在给定标签子集中排名的诊断数据，不能当成实际识别率。

Linux 上以单线程 OpenBLAS 和 NumPy 复现的一次耗时，含特征提取。数字 3,498 条批量前向 0.576 秒，小写 572 条 0.106 秒，Tomoe 6,763 条逐字对比 7.777 秒，Tegaki 53 条 0.055 秒。以上不能换算为 iOS 单次耗时或端到端延迟。

## 复现与验收

Python 3.12，系统需要 gzip 以解开 UNIPEN 的 .Z 归档。预留临时目录，避免覆盖已发布的模型。

```sh
work=$(mktemp -d)
python3 -m venv "$work/venv"
"$work/venv/bin/python" -m pip install numpy==2.2.6 scipy==1.15.3 scikit-learn==1.7.2
"$work/venv/bin/python" ios/ci/inktext/fetch.py "$work"
OPENBLAS_NUM_THREADS=1 "$work/venv/bin/python" ios/ci/inktext/train.py "$work"
shasum -a 256 "$work"/public/*
```

相同环境三次重训的文件哈希一致。其他环境浮点库可能不同。客户端只信任以下固定长度、SHA-256 及固定版本的 GitHub HTTPS 路径，失败时回退到本站，复用已校验的缓存，拒绝跳转和损坏文件。原始许可另由网页构建和主工程声明文件提供。

| 文件 | 字节数 | SHA-256 |
| --- | ---: | --- |
| hanzi-v1.mwt | 1238609 | 8890a0c7abb91c89e9252fa5ce77adadceb3669ecc207853aa61b888b79c3038 |
| notation-v1.mwt | 145422 | 5991806d3c63ca87ef251c0d473906655a96fc3c073f9e3681a90f184b7783d1 |
| ARPHICPL.TXT | 6901 | 3a5e90c0957524a89e48203febcd4492ca4393678abaa7e5b4d70f3ff32b386d |

仓库的 assets/inktext 保留单独发布的数据文件。网页资源构建拷贝到 /write/search-v1/，不放入浏览器自动下载清单。iOS 的 SearchTests.testRealTemporalWeightsRecognizeChineseMathAndLetter 测试校验下载、字形分支、字母和数学神经分类器、纠错融合及 PencilKit 到图像识别的调用路径。
