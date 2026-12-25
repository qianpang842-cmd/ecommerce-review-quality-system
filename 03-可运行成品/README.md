# 可运行成品

这一层是**不需要编译、不需要联网**的运行包。

```
03-可运行成品/
├─ qr-images.tar     四个容器镜像（backend / algo / web / mysql:8.0.40），约 680 MB
├─ offline/          解压即用：docker-compose.yml + 一键启动脚本 + 演示数据
└─ README.md         本文件
```

## 第 0 步：先装 Docker Desktop

运行本系统只需要一个外部依赖：**Docker Desktop**。这台机器上没装过 Docker 的话，请先花十分钟装好，装完再进 `offline/`。

| 项 | 要求 |
|---|---|
| 操作系统 | Windows 10 64 位（2004 及以上）或 Windows 11 |
| 内存 | 8 GB 以上（Docker 分到 4 GB 即可跑） |
| 磁盘 | 空闲 10 GB 以上（镜像 680 MB，解压后约 2 GB，另加数据） |
| CPU | 支持并已开启虚拟化（BIOS 里的 VT-x / AMD-V，任务管理器→性能→CPU 看「虚拟化：已启用」） |
| 权限 | 安装与首次启动需要管理员权限 |

安装步骤：

1. 到 <https://www.docker.com/products/docker-desktop/> 下载 **Docker Desktop for Windows**（4.30 以上版本）。
2. 双击安装包，安装向导里勾选 **Use WSL 2 instead of Hyper-V**（默认就是它），一路下一步，装完**重启电脑**。
3. 重启后从开始菜单启动 Docker Desktop，等左下角鲸鱼图标不再转动、状态显示 **Engine running**。
4. 打开 PowerShell 敲 `docker version`，能看到 `Server: Docker Engine` 一段就说明装好了。

两个常见卡点：

- **报 “WSL kernel version too low” / 提示需要 WSL2**：在管理员 PowerShell 里执行 `wsl --update`，再重启 Docker Desktop。若机器上完全没有 WSL，先执行 `wsl --install --no-distribution` 再重启。
- **报 “Virtualization support not detected”**：说明 BIOS 里没开虚拟化，进 BIOS 打开 VT-x / SVM 后重试。

> 公司或学校发的电脑若禁用了虚拟化，Docker 无法运行，本包也就跑不起来——这不是软件的问题，是策略限制，需要换一台机器。

同时建议**先把镜像包放好**：`qr-images.tar` 与 `offline/` 必须在同一个解压目录里，别只拷 `offline/` 过去。

## 装好之后：三步启动

进 `offline/`，双击 `一键启动.cmd`，等 5–8 分钟（首次要导入 680 MB 镜像、建库、灌 12.5 万条数据），浏览器会自动打开 <http://localhost:8080>。

账号 `admin`，口令 `QrDemo2026!`，验证码固定 `2026`。

脚本会依次做六件事，中途关掉窗口就会中断，请等它打出「准备就绪」：

1. 探测 Docker 引擎；没启动就尝试帮你启动 Docker Desktop，并等它就绪；
2. 把 `qr-images.tar` 导入本地镜像库（`docker load`，只在第一次或换机器时耗时）；
3. 检查 `data/seed/` 是否完整，缺文件就从 `seed.zip` 修复；
4. 选一个没被占用的端口（默认 8080，被占则自动往后找，最多试到 8099）；
5. 起四个容器；
6. 轮询健康接口，直到数据库里 1,120 个商品都导入完成，再打开浏览器。

完整说明（含五类故障处理）见 `offline/三步启动.md`。

## offline 里有什么

| 文件 | 作用 |
|---|---|
| `docker-compose.yml` | 四容器编排。与源码里的那份相比只改了两处：用 `image:` 引用已构建的镜像而非 `build:`，端口改为 `${WEB_PORT:-8080}` 便于自动避让 |
| `一键启动.cmd` | 双击入口，调 PowerShell |
| `一键启动.ps1` | 六步：探引擎 → 导镜像 → 验数据 → 选端口 → 起容器 → 等健康并开浏览器 |
| `data/seed/` | 演示数据 10 个文件（68.7 MB），挂给 backend 做导入源 |
| `seed.zip` | 同一份数据的压缩包，脚本发现数据缺失时用来修复 |

手动启动（不想用脚本时）：

```powershell
cd offline
docker load -i ..\qr-images.tar
docker compose up -d
# 首次约 5 分钟导入数据，之后：
docker compose logs -f backend | Select-String "import"
```

停：`docker compose stop`（保留数据）；`docker compose down`（删容器保留数据卷）；`docker compose down -v`（连数据一起删，下次启动重新导入）。

## 四个容器分别做什么

| 容器 | 镜像 | 端口 | 职责 |
|---|---|---|---|
| `mysql` | mysql:8.0.40 | 仅内部 | 11 张业务表，挂载 `category_dim_avg.sql` 自动建品类基线表 |
| `algo` | quality-review-algo:latest | 仅内部 8001 | 情感、方面、刷评、指数四类计算，纯计算无状态 |
| `backend` | quality-review-backend:latest | 仅内部 8080 | 导入、挖掘调度、指数计算、预警扫描、REST 接口 |
| `web` | quality-review-web:latest | 8080 → 80 | 静态页面 + 反代 `/api` |

只有 `web` 对外暴露端口。数据存在 Docker 卷 `mysql_data` 里，`docker compose down` 不删数据。

## 为什么不提供 exe

做成单文件 exe 需要把前端并进 jar、把算法服务用 PyInstaller 打包、再写启动器，约 3–5 天工作量，且会牺牲"算法与业务分离"这个架构特征（说明书第 9 章讲的部署视图）。Docker 方案的好处是：环境一致、不污染宿主机、换机器只要装一次 Docker Desktop。代价是首次要装 Docker（约 2 GB）。
