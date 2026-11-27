/** 시험이 쓰는 node:sqlite(Node 22.5+)의 일부 형. 설치된 @types/node가 18이라 직접 둔다. */
declare module "node:sqlite" {
  type SqlValue = string | number | bigint | null | Uint8Array;

  export class StatementSync {
    all(...params: SqlValue[]): unknown[];
    get(...params: SqlValue[]): unknown;
    run(...params: SqlValue[]): { changes: number | bigint; lastInsertRowid: number | bigint };
  }

  export class DatabaseSync {
    constructor(path: string);
    exec(sql: string): void;
    prepare(sql: string): StatementSync;
  }
}
