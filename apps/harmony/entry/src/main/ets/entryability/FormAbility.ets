import { Want } from '@kit.AbilityKit'
import { formBindingData, FormExtensionAbility, formInfo } from '@kit.FormKit'
import {
  activeSpace, castFormNormal, deleteForm, FormRecord, normalizeDimension,
  normalizeFormKind, placeholderPayload, readForm, saveForm, toggleWidgetTask, updateFormSize
} from '../data/WidgetData'
import { openWidgetDb, refreshAllForms, refreshPreviewForm, refreshSingleForm } from '../data/WidgetBridge'

function readParam(want: Want, key: string): Object | undefined {
  return want.parameters ? want.parameters[key] : undefined
}

export default class FormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = String(readParam(want, formInfo.FormParam.IDENTITY_KEY) ?? '')
    const formName = String(readParam(want, formInfo.FormParam.NAME_KEY) ?? 'notes')
    const kind = normalizeFormKind(formName)
    const rawDim = readParam(want, formInfo.FormParam.DIMENSION_KEY)
    const dimension = normalizeDimension(
      typeof rawDim === 'number' || typeof rawDim === 'string' ? rawDim : undefined, kind)
    const temporary = readParam(want, formInfo.FormParam.TEMPORARY_KEY) === true
    const editFormId = String(readParam(want, formInfo.FormParam.EDIT_FORM_KEY) ?? '')

    if (formId) {
      if (editFormId) {
        refreshPreviewForm(this.context, editFormId, formId, kind, dimension).catch(() => {
          console.warn('Jotfinch: widget edit preview load deferred')
        })
      } else {
        openWidgetDb(this.context).then(async (db) => {
          const existing = readForm(db, formId)
          const record: FormRecord = existing ? {
            formId: formId,
            kind: kind,
            dimension: dimension,
            space: existing.space,
            section: existing.section,
            folder: existing.folder,
            noteId: existing.noteId,
            temporary: temporary
          } : {
            formId: formId,
            kind: kind,
            dimension: dimension,
            space: activeSpace(db),
            section: 'all',
            folder: '',
            noteId: '',
            temporary: temporary
          }
          saveForm(db, record)
          await refreshSingleForm(this.context, formId, kind, dimension, db)
        }).catch(() => {
          console.warn('Jotfinch: widget initial load deferred')
        })
      }
    }
    return formBindingData.createFormBindingData(placeholderPayload(formId, kind, dimension))
  }

  onCastToNormalForm(formId: string): void {
    if (!formId) return
    openWidgetDb(this.context).then(async (db) => {
      castFormNormal(db, formId)
      await refreshSingleForm(this.context, formId, undefined, undefined, db)
    }).catch(() => {})
  }

  onUpdateForm(formId: string): void {
    if (!formId) return
    refreshSingleForm(this.context, formId).catch(() => {})
  }

  onFormEvent(formId: string, message: string): void {
    if (!formId) return
    openWidgetDb(this.context).then(async (db) => {
      const toggled = toggleWidgetTask(db, message)
      if (toggled) {
        await refreshAllForms(this.context, db)
        try {
          db.emit('jotfinchChanged')
        } catch (_) { /* Best-effort cross-process foreground refresh notification. */ }
      } else {
        await refreshSingleForm(this.context, formId, undefined, undefined, db)
      }
    }).catch(() => {})
  }

  onRemoveForm(formId: string): void {
    if (!formId) return
    openWidgetDb(this.context).then((db) => {
      deleteForm(db, formId)
    }).catch(() => {})
  }

  onSizeChanged(formId: string, newDimension: formInfo.FormDimension, _newRect: formInfo.Rect): void {
    if (!formId) return
    openWidgetDb(this.context).then(async (db) => {
      updateFormSize(db, formId, Number(newDimension))
      await refreshSingleForm(this.context, formId, undefined, Number(newDimension), db)
    }).catch(() => {})
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY
  }
}
