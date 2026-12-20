import { Editor } from './editor'
import { type Note, title } from './model'
import type { Snapshot } from './history'

export function showHistory(
  versions: Snapshot[],
  read: (id: string) => Promise<Blob>,
  restore: (v: Snapshot) => Promise<Note | undefined>,
  opened: (note: Note) => void,
) {
  const dialog = document.querySelector<HTMLDialogElement>('#versions')!
  const close = dialog.querySelector<HTMLButtonElement>('#close-versions')!
  const picker = dialog.querySelector<HTMLSelectElement>('#pick-version')!
  const info = dialog.querySelector('#version-info')!
  const state = dialog.querySelector('#version-state')!
  const submit = dialog.querySelector<HTMLButtonElement>('#restore-version')!
  const container = dialog.querySelector<HTMLElement>('#version-preview')!
  const date = new Intl.DateTimeFormat('zh-CN', {
    dateStyle: 'medium',
    timeStyle: 'medium',
    hourCycle: 'h23',
  })
  close.onclick = () => dialog.close()
  info.textContent = versions.length
    ? '此设备最多保留 20 份。恢复前会保存当前内容。'
    : '还没有历史版本。修改后，可在这里回看本机保存的内容。'
  picker.hidden = submit.hidden = container.hidden = !versions.length
  submit.disabled = false
  picker.replaceChildren()
  state.textContent = ''
  let preview: Editor | undefined
  if (versions.length) {
    for (const [i, v] of versions.entries()) {
      const option = document.createElement('option')
      option.textContent = date.format(v.at) + ' · ' + title(v.note).slice(0, 40)
      option.value = String(i)
      picker.append(option)
    }
    preview = new Editor(
      container,
      () => {},
      () => {},
      read,
      () => {},
    )
    function draw() {
      const { note } = versions[picker.selectedIndex]
      preview!.show(note.blocks, true, false)
      container.scrollTop = 0
      state.textContent = [note.deleted ? '已删除' : '', note.pinned ? '置顶' : '', note.folder || '未分类']
        .filter(Boolean)
        .join(' · ')
    }
    picker.onchange = draw
    draw()
    submit.onclick = async () => {
      submit.disabled = true
      try {
        const result = await restore(versions[picker.selectedIndex])
        if (!dialog.open) return
        if (!result) throw Error('unavailable')
        dialog.close()
        opened(result)
      } catch {
        state.textContent = '恢复失败，请检查本机存储。'
        submit.disabled = false
      }
    }
  }
  dialog.onclose = () => {
    preview?.view.destroy()
    picker.replaceChildren()
    picker.onchange = null
    submit.onclick = null
    state.textContent = ''
    dialog.onclose = null
  }
  dialog.showModal()
}
