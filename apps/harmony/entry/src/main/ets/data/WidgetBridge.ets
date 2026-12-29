import { common } from '@kit.AbilityKit'
import { relationalStore } from '@kit.ArkData'
import { BusinessError } from '@kit.BasicServicesKit'
import { formBindingData, formInfo, formProvider } from '@kit.FormKit'
import { createSchema, Journal } from './Journal'
import { enqueueExternalSync } from './SyncWork'
import { backfillIndex } from './LibraryIndex'
import { scan } from './Sql'
import {
  activeSpace, buildWidgetPayload, deleteForm, FormKind, FormRecord, listForms,
  normalizeDimension, normalizeFormKind, readForm, saveForm
} from './WidgetData'

const ERR_FORM_NOT_EXIST = 16501001
let widgetDb: Promise<relationalStore.RdbStore> | undefined
let refreshTimer: number = -1

function widgetSchemaReady(db: relationalStore.RdbStore): boolean {
  let count = 0
  scan(db, "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('forms','cards','notes','tasks')",
    [], () => { count++ })
  return count === 4
}

function widgetNeedsBackfill(db: relationalStore.RdbStore): boolean {
  let missing = false
  scan(db, 'SELECT 1 FROM notes n WHERE NOT EXISTS (SELECT 1 FROM cards c WHERE c.space=n.space AND c.id=n.id) LIMIT 1',
    [], () => { missing = true })
  return missing
}

export async function openWidgetDb(context: common.Context): Promise<relationalStore.RdbStore> {
  if (!widgetDb) {
    const config: relationalStore.StoreConfig = {
      name: 'jotfinch.db',
      securityLevel: relationalStore.SecurityLevel.S3
    }
    widgetDb = relationalStore.getRdbStore(context, config).then(async (db: relationalStore.RdbStore) => {
      if (!widgetSchemaReady(db)) createSchema(db)
      if (widgetNeedsBackfill(db)) await backfillIndex(db)
      return db
    }).catch((error: Error) => {
      widgetDb = undefined
      throw error
    })
  }
  return widgetDb
}

function isMissingFormError(error: Object): boolean {
  return (error as BusinessError)?.code === ERR_FORM_NOT_EXIST
}

async function pushPayload(db: relationalStore.RdbStore, record: FormRecord): Promise<void> {
  const payload = buildWidgetPayload(db, record)
  const binding = formBindingData.createFormBindingData(payload)
  try {
    await formProvider.updateForm(record.formId, binding)
  } catch (error) {
    if (isMissingFormError(error as Object)) {
      try {
        deleteForm(db, record.formId)
      } catch (_) { /* Ignore stale cleanup error. */ }
    }
  }
}

export async function refreshSingleForm(context: common.Context, formId: string,
  fallbackKind?: FormKind, fallbackDimension?: number, existingDb?: relationalStore.RdbStore): Promise<void> {
  if (!formId) return
  try {
    const db = existingDb ?? await openWidgetDb(context)
    let record = readForm(db, formId)
    if (!record) {
      let kind = fallbackKind
      let dimension = fallbackDimension
      if (!kind || !dimension) {
        try {
          const info: formInfo.RunningFormInfo = await formProvider.getPublishedRunningFormInfoById(formId)
          kind = normalizeFormKind(info.formName)
          dimension = normalizeDimension(info.dimension, kind)
        } catch (_) { /* Fall back to default notes card if host info is unavailable. */ }
      }
      const resolvedKind: FormKind = kind ?? 'notes'
      record = {
        formId: formId,
        kind: resolvedKind,
        dimension: normalizeDimension(dimension, resolvedKind),
        space: activeSpace(db),
        section: 'all',
        folder: '',
        noteId: '',
        temporary: false
      }
      saveForm(db, record)
    }
    await pushPayload(db, record)
  } catch (_) {
    // Widget updates are best effort and must never disrupt app persistence.
  }
}

export async function refreshPreviewForm(context: common.Context, sourceFormId: string, previewFormId: string,
  fallbackKind?: FormKind, fallbackDimension?: number, existingDb?: relationalStore.RdbStore): Promise<void> {
  if (!previewFormId) return
  try {
    const db = existingDb ?? await openWidgetDb(context)
    const source = sourceFormId ? readForm(db, sourceFormId) : undefined
    const resolvedKind: FormKind = source?.kind ?? fallbackKind ?? 'notes'
    const previewRecord: FormRecord = {
      formId: previewFormId,
      kind: resolvedKind,
      dimension: normalizeDimension(fallbackDimension ?? source?.dimension, resolvedKind),
      space: source?.space ?? activeSpace(db),
      section: source?.section ?? 'all',
      folder: source?.folder ?? '',
      noteId: source?.noteId ?? '',
      temporary: true
    }
    const payload = buildWidgetPayload(db, previewRecord)
    const binding = formBindingData.createFormBindingData(payload)
    await formProvider.updateForm(previewFormId, binding)
  } catch (_) {
    // Preview updates are best effort and never persist transient preview IDs.
  }
}

async function syncPublishedForms(db: relationalStore.RdbStore): Promise<FormRecord[]> {
  const saved = new Map<string, FormRecord>()
  for (const item of listForms(db)) saved.set(item.formId, item)
  try {
    const published: formInfo.RunningFormInfo[] = await formProvider.getPublishedRunningFormInfos()
    const space = activeSpace(db)
    for (const info of published) {
      if (!info.formId) continue
      const existing = saved.get(info.formId)
      const kind = normalizeFormKind(info.formName)
      const dim = normalizeDimension(info.dimension, kind)
      if (!existing) {
        const created: FormRecord = {
          formId: info.formId,
          kind: kind,
          dimension: dim,
          space: space,
          section: 'all',
          folder: '',
          noteId: '',
          temporary: false
        }
        saveForm(db, created)
        saved.set(info.formId, created)
      } else if (existing.dimension !== dim || existing.temporary) {
        existing.dimension = dim
        existing.temporary = false
        saveForm(db, existing)
      }
    }
  } catch (_) {
    // getPublishedRunningFormInfos may be unavailable on some previews or tests.
  }
  return Array.from(saved.values())
}

// UI and extension processes do not share a foreground Store. Register a
// one-shot independently of IPC, and recheck the session after the OS await.
export async function externalWrite(context: common.Context, db: relationalStore.RdbStore): Promise<void> {
  try {
    db.emit('jotfinchChanged')
  } catch (_) { /* The UI can be absent. */ }
  try {
    const space = activeSpace(db)
    if (space !== 'local') {
      const journal = new Journal(db, space)
      await enqueueExternalSync(space, context.applicationInfo?.name ?? '',
        () => activeSpace(db) === space && journal.get('paused') !== '1' && journal.hasWork())
    }
  } catch (_) { /* The edit is committed. The next foreground sync can retry. */ }
  await refreshAllForms(context, db)
}

export async function refreshAllForms(context: common.Context,
  existingDb?: relationalStore.RdbStore): Promise<void> {
  try {
    const db = existingDb ?? await openWidgetDb(context)
    const records = await syncPublishedForms(db)
    if (!records.length) return
    await Promise.all(records.map((record: FormRecord) => pushPayload(db, record)))
  } catch (_) {
    // Widget updates are best effort and must never disrupt app persistence.
  }
}

export function scheduleWidgetRefresh(context: common.Context, existingDb?: relationalStore.RdbStore): void {
  if (refreshTimer !== -1) clearTimeout(refreshTimer)
  refreshTimer = setTimeout(() => {
    refreshTimer = -1
    refreshAllForms(context, existingDb).catch(() => {})
  }, 180)
}

export function flushWidgetRefresh(context: common.Context, existingDb?: relationalStore.RdbStore): void {
  if (refreshTimer !== -1) {
    clearTimeout(refreshTimer)
    refreshTimer = -1
  }
  refreshAllForms(context, existingDb).catch(() => {})
}
