-- 当天的上报。汇总后删除，随机标识最多保留到第二天。
CREATE TABLE pings (
  day TEXT NOT NULL,
  id TEXT NOT NULL,
  version TEXT NOT NULL,
  PRIMARY KEY (day, id)
) WITHOUT ROWID;

-- 每天各版本的使用人数，长期保留。
CREATE TABLE daily (
  day TEXT NOT NULL,
  version TEXT NOT NULL,
  users INTEGER NOT NULL,
  PRIMARY KEY (day, version)
) WITHOUT ROWID;
