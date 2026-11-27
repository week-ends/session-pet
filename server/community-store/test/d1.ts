import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

type Row = Record<string, unknown>;

/** node:sqlite 위에 D1 API 중 서버가 쓰는 부분(prepare·bind·first·all·run·batch)을 얹은 시험용 DB. `migrations`는 순서대로 실행할 마이그레이션 파일 이름이다. */
export class SqliteD1 {
  readonly db = new DatabaseSync(":memory:");

  constructor(migrations: string[]) {
    this.db.exec("PRAGMA foreign_keys = ON");
    for (const name of migrations) this.db.exec(readFileSync(new URL(`../migrations/${name}`, import.meta.url), "utf8"));
  }

  prepare(sql: string): SqliteStatement {
    return new SqliteStatement(this.db, sql, []);
  }

  async batch(statements: SqliteStatement[]): Promise<unknown[]> {
    this.db.exec("BEGIN");
    try {
      const out = statements.map((s) => s.execute());
      this.db.exec("COMMIT");
      return out;
    } catch (e) {
      this.db.exec("ROLLBACK");
      throw e;
    }
  }

  rows(sql: string, ...args: (string | number)[]): Row[] {
    return this.db.prepare(sql).all(...args) as Row[];
  }
}

export class SqliteStatement {
  constructor(
    private readonly db: DatabaseSync,
    private readonly sql: string,
    private readonly args: unknown[],
  ) {}

  bind(...args: unknown[]): SqliteStatement {
    return new SqliteStatement(this.db, this.sql, args);
  }

  private params(): (string | number | null)[] {
    return this.args.map((a) => (typeof a === "boolean" ? (a ? 1 : 0) : (a as string | number | null)));
  }

  execute(): { results: Row[]; success: true; meta: { changes: number } } {
    const stmt = this.db.prepare(this.sql);
    if (/^\s*SELECT/i.test(this.sql)) return { results: stmt.all(...this.params()) as Row[], success: true, meta: { changes: 0 } };
    const r = stmt.run(...this.params());
    return { results: [], success: true, meta: { changes: Number(r.changes) } };
  }

  async first<T>(): Promise<T | null> {
    return (this.db.prepare(this.sql).get(...this.params()) as T | undefined) ?? null;
  }

  async all<T>(): Promise<{ results: T[] }> {
    return { results: this.db.prepare(this.sql).all(...this.params()) as T[] };
  }

  async run(): Promise<{ meta: { changes: number } }> {
    return { meta: this.execute().meta };
  }
}
