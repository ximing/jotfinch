import { unifiedDataChannel, uniformDataStruct, uniformTypeDescriptor } from '@kit.ArkData'
import { fileUri } from '@kit.CoreFileKit'
import { BUNDLE_NAME } from '../data/Model'
import { externalFile, SharedDraft } from './Transfer'

export const DROP_OPTIONS: DropOptions = { disableDataPrefetch: true }

const NON_IMAGE_FILE_UTDS: string[] = [
  'general.video',
  'general.audio',
  'general.folder',
  'general.directory',
  'general.archive',
  'general.pdf',
  'general.plain-text',
  'general.html',
  'general.hyperlink'
]

export function allowedDropTypes(): Array<uniformTypeDescriptor.UniformDataType> {
  return [
    uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
    uniformTypeDescriptor.UniformDataType.HYPERLINK,
    uniformTypeDescriptor.UniformDataType.IMAGE,
    uniformTypeDescriptor.UniformDataType.FILE
  ]
}

export function hasDroppableContent(draft: SharedDraft): boolean {
  return draft.text.length > 0 || draft.uris.length > 0
}

function cleanDropText(value: string | undefined): string {
  if (!value) return ''
  return value.replace(/\r\n?/g, '\n').replace(/[\u0000\uFFFC]/g, '').trim()
}

function safeTypes(record: unifiedDataChannel.UnifiedRecord): string[] {
  const result: string[] = []
  try {
    const primary = record.getType()
    if (primary) result.push(primary)
  } catch (_) { /* Mock or legacy record may omit getType. */ }
  try {
    const list = record.getTypes()
    if (list) {
      for (const item of list) {
        if (item && !result.includes(item)) result.push(item)
      }
    }
  } catch (_) { /* Record may not expose multi-entry getTypes. */ }
  return result
}

function safeEntryValue(record: unifiedDataChannel.UnifiedRecord, type: string): unifiedDataChannel.ValueType {
  try {
    return record.getEntry(type)
  } catch (_) {
    return undefined
  }
}

function isAllowedFileType(fileType: string | undefined): boolean {
  const utd = (fileType ?? '').trim().toLowerCase()
  if (!utd || utd === uniformTypeDescriptor.UniformDataType.FILE ||
    utd === uniformTypeDescriptor.UniformDataType.IMAGE) return true
  if (NON_IMAGE_FILE_UTDS.includes(utd)) return false
  try {
    const desc = uniformTypeDescriptor.getTypeDescriptor(utd)
    if (desc) {
      if (desc.belongsTo(uniformTypeDescriptor.UniformDataType.IMAGE)) return true
      if (desc.belongsTo(uniformTypeDescriptor.UniformDataType.VIDEO) ||
        desc.belongsTo(uniformTypeDescriptor.UniformDataType.AUDIO) ||
        desc.belongsTo(uniformTypeDescriptor.UniformDataType.DIRECTORY)) return false
    }
  } catch (_) { /* Unrecognized UTD falls through to byte-level validation in Transfer. */ }
  return true
}

function isImageOrFileUtd(type: string): boolean {
  const lower = type.toLowerCase()
  if (lower === uniformTypeDescriptor.UniformDataType.FILE_URI ||
    lower === uniformTypeDescriptor.UniformDataType.IMAGE ||
    lower === uniformTypeDescriptor.UniformDataType.FILE) return true
  if (lower === 'general.jpeg' || lower === 'general.png' || lower === 'general.webp' ||
    lower === 'general.bmp' || lower === 'general.gif' || lower === 'general.heic' ||
    lower === 'general.heif' || lower === 'general.tiff' || lower === 'general.raw-image') return true
  try {
    const desc = uniformTypeDescriptor.getTypeDescriptor(type)
    if (desc) {
      return desc.belongsTo(uniformTypeDescriptor.UniformDataType.IMAGE) ||
        desc.belongsTo(uniformTypeDescriptor.UniformDataType.FILE)
    }
  } catch (_) { /* Ignore unknown UTDs. */ }
  return false
}

function readHyperlink(record: unifiedDataChannel.UnifiedRecord): string[] {
  let url = ''
  let description = ''
  const entry = safeEntryValue(record, uniformTypeDescriptor.UniformDataType.HYPERLINK)
  if (typeof entry === 'string') {
    url = entry
  } else if (entry && typeof entry === 'object') {
    const link = entry as uniformDataStruct.Hyperlink
    url = link.url ?? ''
    description = link.description ?? ''
  }
  if (!url && !description) {
    const legacy = record as unifiedDataChannel.Hyperlink
    url = legacy.url ?? ''
    description = legacy.description ?? ''
  }
  const cleanUrl = cleanDropText(url)
  const cleanDesc = cleanDropText(description)
  const out: string[] = []
  if (cleanDesc && cleanDesc !== cleanUrl && !cleanUrl.startsWith(cleanDesc)) out.push(cleanDesc)
  if (cleanUrl) out.push(cleanUrl)
  else if (cleanDesc && out.length === 0) out.push(cleanDesc)
  return out
}

function readFileUri(record: unifiedDataChannel.UnifiedRecord, types: string[]): string {
  if (types.includes(uniformTypeDescriptor.UniformDataType.FILE_URI)) {
    const entry = safeEntryValue(record, uniformTypeDescriptor.UniformDataType.FILE_URI)
    if (entry && typeof entry === 'object') {
      const uds = entry as uniformDataStruct.FileUri
      if (!isAllowedFileType(uds.fileType)) return ''
      return (uds.oriUri ?? '').trim()
    }
  }
  const img = record as unifiedDataChannel.Image
  if (img.imageUri) return img.imageUri.trim()
  const file = record as unifiedDataChannel.File
  if (file.uri) return file.uri.trim()
  for (const type of types) {
    if (!isImageOrFileUtd(type)) continue
    const value = safeEntryValue(record, type)
    if (typeof value === 'string' && value.trim()) return value.trim()
  }
  return ''
}

function readPlainText(record: unifiedDataChannel.UnifiedRecord): string {
  const entry = safeEntryValue(record, uniformTypeDescriptor.UniformDataType.PLAIN_TEXT)
  if (typeof entry === 'string') return cleanDropText(entry)
  if (entry && typeof entry === 'object') {
    const text = (entry as uniformDataStruct.PlainText).textContent
    if (text) return cleanDropText(text)
  }
  const legacy = record as unifiedDataChannel.PlainText
  if (legacy.textContent) return cleanDropText(legacy.textContent)
  try {
    const raw = record.getValue()
    if (typeof raw === 'string') return cleanDropText(raw)
  } catch (_) { /* Record may not implement getValue. */ }
  return ''
}

function readHtmlPlain(record: unifiedDataChannel.UnifiedRecord): string {
  const entry = safeEntryValue(record, uniformTypeDescriptor.UniformDataType.HTML)
  if (entry && typeof entry === 'object') {
    const plain = (entry as uniformDataStruct.HTML).plainContent
    if (plain) return cleanDropText(plain)
  }
  const legacy = record as unifiedDataChannel.HTML
  return cleanDropText(legacy.plainContent)
}

export function extractDropped(records: Array<unifiedDataChannel.UnifiedRecord> | undefined,
  bundleName: string = BUNDLE_NAME): SharedDraft {
  const lines: string[] = []
  const uris: string[] = []
  if (!records || !records.length) return { text: '', uris: [] }
  for (const record of records) {
    if (!record) continue
    const types = safeTypes(record)
    if (types.includes(uniformTypeDescriptor.UniformDataType.HYPERLINK)) {
      const linkLines = readHyperlink(record)
      if (linkLines.length > 0) {
        for (const line of linkLines) lines.push(line)
        continue
      }
    }
    if (types.some((t: string) => isImageOrFileUtd(t))) {
      const uri = readFileUri(record, types)
      if (uri) {
        if (externalFile(uri, bundleName)) uris.push(uri)
        continue
      }
    }
    if (types.includes(uniformTypeDescriptor.UniformDataType.PLAIN_TEXT) ||
      types.includes(uniformTypeDescriptor.UniformDataType.TEXT)) {
      const text = readPlainText(record)
      if (text) lines.push(text)
      continue
    }
    if (types.includes(uniformTypeDescriptor.UniformDataType.HTML)) {
      const plain = readHtmlPlain(record)
      if (plain) lines.push(plain)
    }
  }
  const text = lines.join('\n').replace(/[\u0000\uFFFC]/g, '').trim()
  return { text: text, uris: uris }
}

function readSyncDropData(event: DragEvent): Array<unifiedDataChannel.UnifiedRecord> | undefined {
  try {
    const data = event.getData()
    if (!data) return undefined
    const records = data.getRecords()
    return records && records.length > 0 ? records : undefined
  } catch (_) {
    return undefined
  }
}

export function loadDropDraft(event: DragEvent, bundleName: string,
  onDraft: (draft: SharedDraft) => void, onFailed: () => void = () => {}): string {
  let settled = false
  const finish = (records: Array<unifiedDataChannel.UnifiedRecord>): void => {
    if (settled) return
    settled = true
    onDraft(extractDropped(records, bundleName))
  }
  const fail = (): void => {
    if (settled) return
    settled = true
    onFailed()
  }
  try {
    const options: unifiedDataChannel.GetDataParams = {
      progressIndicator: unifiedDataChannel.ProgressIndicator.DEFAULT,
      dataProgressListener: (progress: unifiedDataChannel.ProgressInfo, data: unifiedDataChannel.UnifiedData | null) => {
        if (data !== null && data !== undefined) {
          finish(data.getRecords())
          return
        }
        if (progress.status === unifiedDataChannel.ListenerStatus.CANCELED ||
          progress.status >= unifiedDataChannel.ListenerStatus.INNER_ERROR) {
          fail()
        }
      }
    }
    return event.startDataLoading(options)
  } catch (_) {
    const immediate = readSyncDropData(event)
    if (immediate) {
      finish(immediate)
      return ''
    }
    setTimeout(() => {
      const retried = readSyncDropData(event)
      if (retried) finish(retried)
      else fail()
    }, 1500)
    return ''
  }
}

export function buildTextDragData(text: string): unifiedDataChannel.UnifiedData | undefined {
  const clean = cleanDropText(text)
  if (!clean) return undefined
  const record = new unifiedDataChannel.PlainText()
  record.textContent = clean
  return new unifiedDataChannel.UnifiedData(record)
}

export function buildImageDragData(uri: string): unifiedDataChannel.UnifiedData | undefined {
  const clean = uri.trim()
  if (!clean) return undefined
  const record = new unifiedDataChannel.Image()
  record.imageUri = clean
  return new unifiedDataChannel.UnifiedData(record)
}

export function buildImagePathDragData(path: string): unifiedDataChannel.UnifiedData | undefined {
  const clean = path.trim()
  if (!clean) return undefined
  return buildImageDragData(fileUri.getUriFromPath(clean))
}
