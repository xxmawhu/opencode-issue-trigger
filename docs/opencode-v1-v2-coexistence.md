# OpenCode v1 / v2 插件共存要点

适用：本机需同时用 opencode 1.x 与 2.x 加载同一份 npm 插件包 `opencode-issue-trigger`。
以下结论均由隔离 HOME 实测得出，不是推断。

## 宿主加载范围

| 宿主 | `plugin/` 散文件 | `plugin/` 一级子目录 | `plugins/` 散文件 | `plugins/` 一级子目录 |
|------|------------------|----------------------|-------------------|------------------------|
| 1.18.14 | 加载 | 忽略 | 加载 | 忽略 |
| 2.2.5 | 加载 | 加载 | 加载 | 加载 |

含义：安装目录里**任何**散文件与子目录都会被至少一代宿主当作插件，没有“某一代看不到”的保险位。

## 默认导出契约

- 两代都只读 `default`。
- v1：必须是对象且带 `server()`（`must default export an object with server()`）；带 `tui` 字段会被拒。
- v2：必须是对象且带 `id` + (`setup` | `effect`)；函数默认导出报 `Expected object at ["default"]`，无默认导出报 `Missing key at ["default"]`。
- 通用写法：单对象 `{ id, server, setup }`，两代各自取用，互不干扰。
- 对象必须直接作为默认导出：不包 `define()`（当前是恒等函数，无收益）、不做对象展开（会丢掉未来版本可能附加的不可枚举品牌标记）。

## 入口判别：认注册面，不认版本号

实测：`opencode 1.18.14` / `1.19.5` 的 `server(input)` 携带 `directory` 与 `client.session`；TUI 会把配置形状对象传给 `setup`（`options/agent/catalog/...`，无 client、无 location、无 session）。

判别规则（两代各查自己的注册面）：

- `server`：`directory|worktree` 是字符串，且 `client.session.list` 与 `client.session.prompt|promptAsync` 是函数 → 执行 v1 接线；否则返回空钩子表，不做事。
- `setup`：`location.directory` 是字符串，且顶层 `session.list`、`session.prompt` 是函数 → 执行 v2 接线；否则返回 `undefined`，不做事。
- 全程不读版本号：版本是宿主可给可不给的弱信号，注册面有无是强事实。v1 配置回调、未知形态上下文都因缺 v2 注册面自然落入不动作分支。

v2 路径用到的 ctx 接口（`event.subscribe`、`session.hook`、`session.list`、`session.prompt`）仍要先判 `typeof === "function"`。

## 共享库位置

- 共享库位于 npm 包内 `issue-trigger-lib/`，入口 `plugin/issue-trigger.ts` 用 `../issue-trigger-lib/index.mjs` 相对导入。
- 宿主只加载配置 `plugin`（v1）或 `plugins`（v2）数组指向的包入口，不会扫描包内子目录，因此共享库不会像放在宿主 `plugin/` 扫描目录内那样被当作独立插件加载。
- 旧的散文件/目录布局（`~/.config/opencode/plugin/issue-trigger.ts` + `~/.config/opencode/issue-trigger-lib/`）会被宿主按目录自动发现规则加载：
  - 放在 `plugin/` 子目录的代价：v2 会把它当独立插件加载；无默认导出导致加载失败并告警，有默认导出则多一次加载并依赖 v2 的 **id 去重** 才不重复激活。
  - 库放在 `plugins/` 子目录时 v1 看不到，但 v2 仍会当插件加载。
  - npm 包布局没有上述问题，迁移时需删除旧的散文件与库目录。

## 安装布局

- 通过 `opencode plugin add opencode-issue-trigger`（或手工把包名写进配置数组）安装，宿主把 npm 包拉到自己的缓存目录后从 `package.json` 入口加载。
- 实测缓存位置：v1 为 `~/.cache/opencode/packages/opencode-issue-trigger@latest/node_modules/opencode-issue-trigger`；v2 为 `~/.cache/opencode/npm/opencode-issue-trigger@latest/node_modules/opencode-issue-trigger`。
- 入口只有一份：包内 `plugin/issue-trigger.ts`；不要同时装到宿主 `plugin/<name>.ts` 与 `plugins/<name>/index.ts`，两代都会各加载一次。若必须双入口，两者必须导入同一对象且 `id` 一致。

## 配置层

- 不要在同一份 `opencode.json(c)` 里同时写 `plugin` 与 `plugins` 键：v1 不认 `plugins`，双写会导致 v1 启动失败。
- npm 包靠配置键加载：v1 用 `"plugin": ["opencode-issue-trigger"]`，v2 用 `"plugins": ["opencode-issue-trigger"]`；配置键与宿主代际不匹配时包不会被加载。

## 事件订阅写法（v2）

- `ctx.event.subscribe({ signal })` 返回 `AsyncIterable`，用 `for await` 消费；循环体里**不要 `return`** 跳过事件（会永久结束订阅），用 `continue` 或把单事件处理封成函数。
- 订阅必须异步启动（`void (async () => { ... })()`），`setup` 要尽快返回清理函数；在 `setup` 里 `await for await` 会让宿主认为初始化卡死。
- 清理函数里 `controller.abort()`；循环异常仅在未 abort 时告警。
- 入口文件不要顶层静态导入宿主 SDK，保持零运行时依赖。

## 版本口径

- 本项目实测：opencode 1.18.14 接受对象默认导出并调用 `server()`；2.2.5 读取 `id` + `setup`。
- 外部建议口径为「对象入口需 v1 ≥ 1.18.29」。两者不冲突：1.18.14 实测可用，更老版本未验证；面向未知 v1 版本分发时按 ≥1.18.29 声明更稳妥。

## 激活次数

- v2 按 `id` 去重：同一 `id` 多次加载只调用一次 `setup`（实测同 id 3 次加载 → 1 次 `setup`；不同 id 3 次加载 → 3 次 `setup`）。
- v1 不去重：`plugin/` 与 `plugins/` 的散文件各调一次 `server()`。
- 因此业务状态需要跨加载共享时（如目录级 watcher），按目录做引用计数，避免多入口重复注入。

## 验证方法（两代各 ≥3 次）

```bash
# v2：应为 0 行
HOME=<sandbox> <opencode2> --standalone --print-logs --log-level debug debug agents 2>&1 | grep -c 'failed to load plugin'
# v2：确认只加载期望的入口（排查子目录误加载）
HOME=<sandbox> <opencode2> --standalone --print-logs --log-level debug debug agents 2>&1 | grep 'loading plugin'
# v1：真实加载检查（要在目标项目目录内执行，配置数组写 "plugin": ["<name>"]）
cd <project> && HOME=<sandbox> <opencode> run "hi" --model nonexistent/nonexistent --print-logs --log-level DEBUG 2>&1 | grep -E 'failed to load plugin|<name> loaded'
# npm 包安装后确认代际对应的配置键：v1 写 plugin，v2 写 plugins（不要双写）
grep -E '"(plugin|plugins)"' <sandbox>/.config/opencode/opencode.json
```

本地未发布包的回归可在隔离 HOME 的缓存目录放置 `npm pack` 产物，或对已发布包使用 `opencode plugin add`；完整链路见 `scripts/verify-regression.sh`。

只查 `failed to load plugin` 为 0 不够：多入口/库误加载在没有默认导出时才会报错，有默认导出时静默多加载一次。
