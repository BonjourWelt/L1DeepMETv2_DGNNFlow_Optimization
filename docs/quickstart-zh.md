# 中文快速开始

这个工程复现 L1DeepMETv2 的节点投影优化。主机先生成邻接行，RTL 完成粒子编码、两层 EdgeConv、粒子权重预测和缺失横动量（MET）累加。默认实验在 CPU 上运行，用周期数和 AXI 传输次数比较不同调度方式，无需指定器件和时钟频率。

## 先检查算术和接口

在小端主机上准备 Python 3.10 及以上版本、Verilator 5、GNU Make 和支持 C++20 的 g++。在仓库根目录执行以下命令。

```sh
python -m pip install -r requirements.txt
python run.py fetch
python -m unittest discover -s tests -v
python run.py prepare smoke
python run.py build projection -j 4
python run.py replay smoke --stress
```

首次运行只下载权重。Python 逐边计算和节点投影的结果须逐项一致。随后，仿真器在串行、连续和带反压的三种条件下检查 12 个合成事件的邻接行、粒子权重和 MET 写回。每种模式都会输出已核验的事件数和周期统计。

## 用相同事件比较吞吐量

```sh
python run.py fetch --events
python run.py prepare paired
python run.py replay paired --stress -j 4
```

程序从九个文件组中各抽取 100 个有边的合法事件。串行模式等上一个事件写回后再提交，连续模式在接口就绪时提交下一项。吞吐量之比取两种模式平均完成间隔的倒数之比。每组各有 99 个间隔，统计时排除跨组间隔。反压测试单独列出。

全样本验证时，将准备和回放两条命令中的 `paired` 都换成 `full`。完整回放耗时较长。使用 `-j` 可以控制并行进程数。

## 评估 MET 精度

在同一 Python 环境中安装 [PyTorch 2 或更高版本](https://pytorch.org/get-started/locally/)，CPU 版即可。下载事件包后可独立运行以下两条命令。第一条检查前 50 个事件，第二条对全样本进行配对重采样。

```sh
python run.py evaluate --limit 50
python run.py evaluate --bootstrap 2000
```

[设计说明](design.md)给出投影公式、定点格式和数据包布局。[复现协议](reproduction.md)说明离线输入、样本筛选、统计口径及可选的 DGNNFlow 原版 HLS 对照流程。下载文件、生成的存储器内容、日志和测量结果都保存在本地 `build/` 目录。
