import { Configuration, ConfigurationConstant, UIExtensionContentSession, Want } from '@kit.AbilityKit'
import { FormEditExtensionAbility, formInfo } from '@kit.FormKit'

export default class FormEditAbility extends FormEditExtensionAbility {
  private storage?: LocalStorage

  onSessionCreate(want: Want, session: UIExtensionContentSession): void {
    const params = want.parameters
    const rawId = params?.['cardId'] ?? params?.['formId'] ??
      params?.[formInfo.FormParam.EDIT_FORM_KEY] ?? params?.[formInfo.FormParam.IDENTITY_KEY] ?? ''
    const rawPreviewId = params?.['previewCardId'] ?? ''
    const formId = typeof rawId === 'string' || typeof rawId === 'number' ? String(rawId) : ''
    const previewFormId = typeof rawPreviewId === 'string' || typeof rawPreviewId === 'number' ? String(rawPreviewId) : ''
    const dark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
    const storage = new LocalStorage()
    storage.setOrCreate('editFormId', formId)
    storage.setOrCreate('editPreviewFormId', previewFormId)
    storage.setOrCreate('editDark', dark)
    this.storage = storage
    try {
      session.loadContent('pages/WidgetEdit', storage)
    } catch (_) {
      console.warn('Jotfinch: failed to load widget edit page')
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.storage?.setOrCreate('editDark', newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
  }

  onSessionDestroy(_session: UIExtensionContentSession): void {
    this.storage = undefined
  }
}
