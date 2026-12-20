# 检测逻辑回归测试

在仓库根目录运行；使用模拟数据，不访问路由器或真实节点。

```sh
ruby tests/latency_backend_test.rb
ruby tests/failover_test.rb
ruby tests/failover_apply_test.rb
ruby tests/failover_watch_test.rb
npm install --prefix tests --no-save --package-lock=false linkedom
node tests/latency_ui_test.cjs
node tests/failover_ui_test.cjs
node tests/tooltip_ui_test.cjs
node tests/luci_tabs_test.cjs
python tests/installer_test.py
python tests/installer_menu_test.py
```

Ruby 测试复用 YAML；`linkedom` 仅用于开发时模拟 DOM，不是插件运行依赖，不需要上传到路由器。没有独立 npm 构建流程。

后端覆盖节点接口参数、全局/直连/规则模式、停用入口，以及配置和策略变更。前端覆盖 5 条并发、单行只发起一个节点请求、成功/无数值/错误后立即恢复刷新按钮、表格列数、保存只刷新修改行和旧结果丢弃。测试禁止后台追加入口检测请求。

这些测试不替代目标 OpenWrt / LuCI 环境的渲染及网络实测。

悬浮提示测试覆盖禁用按钮、键盘聚焦和 Esc、弹窗层级、屏幕边界、动态提示更新及节点文本安全显示。

安装测试需要 Python 3 和 POSIX sh，将所有路由器绝对路径替换为仓库内临时夹具，并模拟网络和 Ruby 边界。覆盖分区菜单、UTF-8 对齐、本地安装、在线下载安装、版本判断、源码完整备份与排除规则、同名备份、部署恢复、非法归档/校验失败和更新失败回滚。模拟发布包增加仅新版安装器认识的文件，验证新版脚本接管、并发互斥、缺失校验项、部署失败时新增文件清理、旧文件和服务状态恢复，以及使用 `upgrade.sh` 从五文件布局升级。不会访问 GitHub、执行真实安装或改动系统目录；不代替 BusyBox/OpenWrt 实测。

菜单测试检查方括号操作提示、按键切换不重复清屏或重绘标题、计数更新、翻页清除旧行，以及终端模式和光标恢复；同时检查三类操作的结果和错误信息框、返回提示右对齐及不重复显示运行环境。

故障转移测试覆盖旧配置、独立组生成与清理、优先级、全故障恢复、空闲窗口、控制器错误分类和切换前冲突检查。watch 测试运行真实 Ruby 线程与计时器，替换控制器和文件边界。DOM 测试检查单行测速、标签提示、多选、拖动与键盘排序、取消拖动、顺序保存与删除保护。安装测试使用模拟服务命令，覆盖无服务旧备份清理与失败回滚。

LuCI 标签页测试模拟首次访问时的空标签页判定，验证 OpenClash 预览按钮保留原有 data-tab 属性且不干扰 LuCI 原生标签页。

分组选择测试覆盖卡片回填、主节点冲突、清除按钮显隐、取消编辑保留原绑定、无分组提示及保存后解除绑定。
