// POST /ping   {"id": "<当天的随机标识>", "version": "0.1.2"}
// GET  /stats  公开的汇总数字
//
// 只保存日期、随机标识和版本号。IP 只用于限制请求频率，不写入数据库。

const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const VERSION = /^\d{1,3}(\.\d{1,3}){2}$/;

const today = (now = Date.now()) => new Date(now).toISOString().slice(0, 10);

async function ping(request, env) {
  const { success } = await env.LIMIT.limit({ key: request.headers.get("CF-Connecting-IP") ?? "local" });
  if (!success) return new Response(null, { status: 429 });
  const text = await request.text();
  let body;
  try {
    body = text.length <= 200 ? JSON.parse(text) : null;
  } catch {
    body = null;
  }
  if (!ID.test(body?.id) || !VERSION.test(body?.version)) return new Response(null, { status: 400 });
  // 同一标识当天重复上报只算一次。
  await env.DB.prepare("INSERT OR IGNORE INTO pings (day, id, version) VALUES (?, ?, ?)")
    .bind(today(), body.id, body.version)
    .run();
  return new Response(null, { status: 204 });
}

async function stats(env) {
  const [live, history] = await env.DB.batch([
    env.DB.prepare("SELECT version, COUNT(*) AS users FROM pings WHERE day = ? GROUP BY version").bind(today()),
    // 汇总还没运行时，前一天的数据仍在 pings 里。
    env.DB.prepare(
      `SELECT day, version, users FROM daily WHERE day >= ?1
       UNION ALL
       SELECT day, version, COUNT(*) FROM pings WHERE day >= ?1 AND day < ?2 GROUP BY day, version
       ORDER BY day`,
    ).bind(today(Date.now() - 90 * 864e5), today()),
  ]);
  const sum = (rows) => rows.reduce((total, row) => total + row.users, 0);
  const versions = (rows) => Object.fromEntries(rows.map((row) => [row.version, row.users]));
  const days = Map.groupBy(history.results, (row) => row.day);
  return Response.json(
    {
      updated: new Date().toISOString(),
      today: { date: today(), users: sum(live.results), versions: versions(live.results) },
      days: [...days].map(([date, rows]) => ({ date, users: sum(rows), versions: versions(rows) })),
    },
    { headers: { "Access-Control-Allow-Origin": "*", "Cache-Control": "public, max-age=300" } },
  );
}

/** 把已经结束的日子汇总成人数，并删除随机标识。 */
async function summarize(env) {
  await env.DB.batch([
    env.DB.prepare(
      "INSERT OR REPLACE INTO daily (day, version, users) SELECT day, version, COUNT(*) FROM pings WHERE day < ? GROUP BY day, version",
    ).bind(today()),
    env.DB.prepare("DELETE FROM pings WHERE day < ?").bind(today()),
  ]);
}

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/ping" && request.method === "POST") return ping(request, env);
    if (pathname === "/stats" && request.method === "GET") return stats(env);
    return new Response(null, { status: 404 });
  },
  scheduled: (_event, env) => summarize(env),
};
