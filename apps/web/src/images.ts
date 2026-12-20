import type { StoredImage } from './db'
import { uuid } from './model'

const invalid = '请选择 10 MiB 以内的 PNG、JPEG 或 WebP 图片。'
const pixels = 64000000

// Never trust a filename or a pasteboard's MIME label. Only local file
// payloads are read; pasted text and remote URLs stay in the editor.
export async function original(blob: Blob) {
  if (blob.size < 12 || blob.size > 10485760) throw Error(invalid)
  const bytes = new Uint8Array(await blob.slice(0, 12).arrayBuffer())
  const head = String.fromCharCode(...bytes)
  let type: string
  if (head.startsWith('\x89PNG\r\n\x1a\n')) type = 'image/png'
  else if (head.startsWith('\xff\xd8\xff')) type = 'image/jpeg'
  else if (head.startsWith('RIFF') && head.endsWith('WEBP')) type = 'image/webp'
  else throw Error(invalid)
  return blob.type === type ? blob : blob.slice(0, blob.size, type)
}

export function attachmentName(id: string, type: string) {
  const extension = type === 'image/jpeg' ? 'jpg' : type === 'image/webp' ? 'webp' : 'png'
  return id.replace(/[^a-z0-9-]/gi, '') + '.' + extension
}

export async function collectImages(files: File[]): Promise<StoredImage[]> {
  const images: StoredImage[] = []
  for (const file of files) {
    const body = await original(file)
    const image = new Image()
    const url = URL.createObjectURL(body)
    try {
      image.src = url
      await new Promise<void>((resolve, reject) => {
        image.onload = () => resolve()
        image.onerror = () => reject(Error('图片无法读取，未插入这批图片。'))
      })
      if (!image.naturalWidth || !image.naturalHeight || image.naturalWidth * image.naturalHeight > pixels)
        throw Error('单张图片不能超过 6400 万像素。')
      images.push({ id: uuid(), body })
    } finally {
      image.removeAttribute('src')
      URL.revokeObjectURL(url)
    }
  }
  return images
}

export function download(name: string, blob: Blob) {
  const a = document.createElement('a')
  const url = URL.createObjectURL(blob)
  a.download = name
  a.href = url
  document.body.append(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 30000)
}

async function png(blob: Blob) {
  if (blob.type === 'image/png') return blob
  const image = await createImageBitmap(blob)
  try {
    if (image.width * image.height > pixels) throw Error('size')
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const context = canvas.getContext('2d')
    if (!context) throw Error('canvas')
    context.drawImage(image, 0, 0)
    return await new Promise<Blob>((resolve, reject) =>
      canvas.toBlob((bytes) => (bytes ? resolve(bytes) : reject()), 'image/png'),
    )
  } finally {
    image.close()
  }
}

export function preview(id: string, blob: Blob) {
  const viewer = document.querySelector<HTMLDialogElement>('#viewer')!
  const image = viewer.querySelector('img')!
  const hint = viewer.querySelector('output')!
  const save = viewer.querySelector<HTMLButtonElement>('#save-image')!
  const copy = viewer.querySelector<HTMLButtonElement>('#copy-image')!
  const zoom = viewer.querySelector<HTMLButtonElement>('#zoom-image')!
  const close = viewer.querySelector<HTMLButtonElement>('#close-viewer')!
  const url = URL.createObjectURL(blob)
  const dimensions = () => image.naturalWidth + ' × ' + image.naturalHeight
  hint.textContent = ''
  image.onload = () => {
    hint.textContent = dimensions()
  }
  image.src = url
  const toggle = () => {
    const actual = viewer.classList.toggle('actual')
    zoom.textContent = actual ? '适合窗口' : '实际大小'
  }
  image.onclick = zoom.onclick = toggle
  save.onclick = () => download(attachmentName(id, blob.type), blob)
  copy.onclick = async () => {
    try {
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': png(blob) })])
      if (viewer.open && image.src === url) hint.textContent = '图片已复制'
    } catch {
      if (viewer.open && image.src === url) hint.textContent = '无法复制，可右键图片或保存原图'
    }
  }
  close.onclick = () => viewer.close()
  viewer.onkeydown = (e) => {
    if (e.key === ' ' && e.target === close) {
      e.preventDefault()
      viewer.close()
    }
  }
  viewer.onclick = (e) => {
    if (e.target === viewer || e.target === image.parentElement) viewer.close()
  }
  viewer.onclose = () => {
    image.removeAttribute('src')
    viewer.classList.remove('actual')
    zoom.textContent = '实际大小'
    save.onclick = copy.onclick = null
    URL.revokeObjectURL(url)
    viewer.onclose = null
  }
  viewer.showModal()
  close.focus()
}
