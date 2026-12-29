///|
/// The store's migration steps, in order: step `n` takes it from
/// `user_version` `n - 1` to `n`, each in a transaction of its own, run as
/// the store is opened (`tide-cli help database`). Only ever appended: a
/// released step is never edited, since stores past it never run it again.
/// The runtime keeps its own tables, `changes` and `store_config`, beside
/// these.
pub let migrations : Array[String] = [
  (
    #|CREATE TABLE plans (
    #|  id TEXT PRIMARY KEY,
    #|  plan TEXT NOT NULL
    #|);
    #|CREATE TABLE progress (
    #|  plan_id TEXT NOT NULL REFERENCES plans(id),
    #|  repo TEXT NOT NULL,
    #|  progress TEXT NOT NULL,
    #|  PRIMARY KEY (plan_id, repo)
    #|);
  ),
  (
    #|CREATE TABLE nights (
    #|  id INTEGER PRIMARY KEY,
    #|  night TEXT NOT NULL
    #|);
  ),
]
