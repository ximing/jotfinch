import {
  DocType,
  DocumentScanner,
  DocumentScannerConfig,
  EditTab,
  FilterId,
  SaveOption,
  ShootingMode
} from '@kit.VisionKit'

const DOC_SCAN_MAX_PAGES = 20

export function canScanDocument(): boolean {
  try {
    return canIUse('SystemCapability.AI.Component.DocScan')
  } catch (_) {
    return false
  }
}

@Component
export struct DocScanSheet {
  onComplete: (uris: string[]) => void = () => {}
  onCancel: () => void = () => {}
  onError: (code: number) => void = () => {}

  private config: DocumentScannerConfig = new DocumentScannerConfig()
  private settled: boolean = false

  aboutToAppear(): void {
    this.settled = false
    this.config.supportType = [DocType.DOC]
    this.config.saveOptions = [SaveOption.JPG]
    this.config.maxShotCount = DOC_SCAN_MAX_PAGES
    this.config.isGallerySupported = true
    this.config.defaultFilterId = FilterId.STRENGTHEN
    this.config.defaultShootingMode = ShootingMode.MANUAL
    this.config.editTabs = [EditTab.ROTATE_TAB, EditTab.DELETE_TAB, EditTab.RESHOOT_TAB]
    this.config.isShareable = false
  }

  private handleResult(code: number, saveType: SaveOption, uris: string[]): void {
    if (this.settled) return
    this.settled = true
    if (code === 200) {
      if (saveType === SaveOption.JPG && uris && uris.length > 0) {
        this.onComplete(uris.slice())
      } else if (!uris || uris.length === 0) {
        this.onCancel()
      } else {
        this.onError(code)
      }
      return
    }
    if (code === -1) {
      this.onCancel()
      return
    }
    this.onError(code)
  }

  build() {
    Column() {
      DocumentScanner({
        scannerConfig: this.config,
        onResult: (code: number, saveType: SaveOption, uris: string[]) => {
          this.handleResult(code, saveType, uris)
        }
      }).size({ width: '100%', height: '100%' })
    }.width('100%').height('100%').backgroundColor(Color.Black)
  }
}
