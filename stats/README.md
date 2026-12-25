# 匿名使用统计

**目前没有启用。** 应用没有填写接收地址，不会发送任何统计请求。

启用后，StitchWindow 每天上报一次，这里负责接收和汇总，运行在 Cloudflare Workers 和 D1 上。

- `POST /ping`：接收 `{"id": "<当天的随机标识>", "version": "0.1.2"}`，返回 204。
- `GET /stats`：公开的汇总数字，允许跨域读取，缓存 5 分钟。

标识由应用每天重新生成，不同日期之间无法对应到同一个人。服务按世界时分日，每天 0 点 10 分把前一天汇总成人数，并删除标识。IP 只用于限制请求频率，不写入数据库，也不开启请求日志。

任何人都能向 `/ping` 发送请求，数字只能当作估计。

## 部署

```bash
npx wrangler login
npx wrangler d1 create stitchwindow-stats   # 把返回的 database_id 填进 wrangler.jsonc
npx wrangler d1 migrations apply stitchwindow-stats --remote
npx wrangler deploy
```

然后把服务地址填进 `Sources/StitchWindow/UsageReporter.swift` 的 `service`，并在项目 README 的「权限与隐私」里写明。
