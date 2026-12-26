import { Filter, LibraryReader, Preview } from '../data/LibraryIndex'

const PAGE_SIZE = 48
const MAX_PAGES = 5

// ArkUI may ask for an arbitrary index after rotation or scroll restoration.
// Fetch just the containing SQL page and retain a bounded sliding cache.
export class CardSource implements IDataSource {
  private listeners: DataChangeListener[] = []
  private pages: Map<number, Preview[]> = new Map<number, Preview[]>()
  private filter: Filter = { section: 'all', folder: '', tasks: false, query: '' }
  private reader?: LibraryReader
  private size: number = 0
  failed: () => void = () => {}

  reload(reader: LibraryReader, filter: Filter, total: number): void {
    this.reader = reader
    this.filter = filter
    this.size = total
    this.pages.clear()
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }

  totalCount(): number { return this.size }

  getData(index: number): Preview {
    const offset = Math.floor(index / PAGE_SIZE) * PAGE_SIZE
    let rows = this.pages.get(offset)
    if (!rows && this.reader && index >= 0 && index < this.size) {
      try {
        rows = this.reader.rows(this.filter, offset, PAGE_SIZE)
      } catch (_) {
        // Report after the current ArkUI build. Cache an empty page until
        // reload so each requested row does not repeat a failed SQL operation.
        rows = []
        setTimeout(this.failed, 0)
      }
      if (this.pages.size >= MAX_PAGES) {
        const keys = Array.from(this.pages.keys())
        this.pages.delete(keys[0])
      }
      this.pages.set(offset, rows)
    }
    // A deletion from another process can land between the count and fetch.
    // The next reload removes this transient, non-actionable row.
    return rows?.[index - offset] ?? {
      id: '', target: String(index), title: '', summary: '', updatedAt: 0,
      pinned: false, folder: '', hasChecks: false, task: false, checked: false
    }
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener)
  }
}
