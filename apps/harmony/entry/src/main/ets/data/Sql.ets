import { relationalStore } from '@kit.ArkData'

export type Bindings = relationalStore.ValueType[]

// Keep SQL, parameters and platform diagnostics out of user-visible errors.
// Exceptions must still escape so the surrounding write rolls back.
export function execute(db: relationalStore.RdbStore, sql: string, args: Bindings = []): void {
  try {
    db.executeSync(sql, args)
  } catch (_) {
    throw new Error('本机写入失败，请检查存储空间后重试')
  }
}

export function scan(db: relationalStore.RdbStore, sql: string, args: Bindings, visit: (row: string[]) => void): void {
  try {
    const cursor = db.querySqlSync(sql, args)
    try {
      const columns = cursor.columnCount
      while (cursor.goToNextRow()) {
        const values: string[] = []
        for (let column = 0; column < columns; column++) values.push(cursor.getString(column))
        visit(values)
      }
    } finally {
      cursor.close()
    }
  } catch (_) {
    throw new Error('读取本机数据失败，请重新打开备忘录')
  }
}

export function atomic(db: relationalStore.RdbStore, action: () => void): void {
  let started = false
  try {
    db.beginTransaction()
    started = true
    action()
    db.commit()
  } catch (error) {
    if (started) {
      try {
        db.rollBack()
      } catch (_) {
        throw new Error('本机事务未完成，请重新打开备忘录')
      }
    }
    throw new Error((error as Error).message || '无法保存备忘')
  }
}
