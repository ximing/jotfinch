/** Store originals as-is. Only the current file is read for its checksum.
 * ZIP32, UTF-8 names, no optional fields (PKWARE APPNOTE sections 4.3–4.4).
 */
const crcTable = new Uint32Array(256)
for (let n = 0; n < 256; n++) {
  let c = n
  for (let bit = 0; bit < 8; bit++) c = (c >>> 1) ^ (c & 1 ? 0xedb88320 : 0)
  crcTable[n] = c
}

async function checksum(blob: Blob) {
  let c = 0xffffffff
  const bytes = new Uint8Array(await blob.arrayBuffer())
  for (const byte of bytes) c = (c >>> 8) ^ crcTable[(c ^ byte) & 255]
  return c ^ 0xffffffff
}

export async function archive(files: Map<string, Blob>) {
  const data: BlobPart[] = [],
    directory: BlobPart[] = []
  const now = new Date()
  const time = (now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1)
  const date = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate()
  const tooLarge = () => Error('导出内容太多，请分批导出。')
  if (files.size >= 65535) throw tooLarge()
  let offset = 0
  for (const [path, blob] of files) {
    const name = new TextEncoder().encode(path)
    if (name.length > 65535 || offset + blob.size + 30 + name.length >= 0xffffffff) throw tooLarge()
    const local = new DataView(new ArrayBuffer(30))
    local.setUint32(0, 0x04034b50, true)
    local.setUint16(4, 20, true)
    local.setUint16(6, 0x800, true)
    local.setUint16(10, time, true)
    local.setUint16(12, date, true)
    local.setUint32(14, await checksum(blob), true)
    local.setUint32(18, blob.size, true)
    local.setUint32(22, blob.size, true)
    local.setUint16(26, name.length, true)
    data.push(local, name, blob)
    const entry = new DataView(new ArrayBuffer(46))
    entry.setUint32(0, 0x02014b50, true)
    entry.setUint16(4, 20, true)
    new Uint8Array(entry.buffer, 6, 26).set(new Uint8Array(local.buffer, 4))
    entry.setUint32(42, offset, true)
    directory.push(entry, name)
    offset += 30 + name.length + blob.size
  }
  const central = new Blob(directory)
  if (offset + central.size + 22 >= 0xffffffff) throw tooLarge()
  const end = new DataView(new ArrayBuffer(22))
  end.setUint32(0, 0x06054b50, true)
  end.setUint16(8, files.size, true)
  end.setUint16(10, files.size, true)
  end.setUint32(12, central.size, true)
  end.setUint32(16, offset, true)
  return new Blob([...data, central, end], { type: 'application/zip' })
}
