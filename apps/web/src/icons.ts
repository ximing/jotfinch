const paths: Record<string, string> = {
  more: 'M12 2.5a9.5 9.5 0 1 1 0 19 9.5 9.5 0 1 1 0-19ZM7.5 12h.2m4.2 0h.2m4.2 0h.2',
  history: 'M3 11a9 9 0 1 1 2 7M3 5v6h6m3-4v5l3 2',
  download: 'M12 3v12m-5-5 5 5 5-5M4 15v4q0 2 2 2h12q2 0 2-2v-4',
  copy: 'M9 8h10q2 0 2 2v9q0 2-2 2H9q-2 0-2-2v-9q0-2 2-2Zm-6 8V5q0-2 2-2h10',
  sidebar: 'M5 4h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2V6q0-2 2-2ZM9 4v16M5.8 8h.6m-.6 3h.6',
  note: 'M6 3.5h12q2 0 2 2v13q0 2-2 2H6q-2 0-2-2v-13q0-2 2-2ZM4 8h16M8 12h8m-8 4h5',
  folder: 'M3 6q0-1.7 2-1.7h4l2.4 2.5H19q2 0 2 2v9q0 1.8-2 1.8H5q-2 0-2-2ZM3 10h18',
  newFolder: 'M3 6q0-1.7 2-1.7h4l2.4 2.5H19q2 0 2 2v9q0 1.8-2 1.8H5q-2 0-2-2ZM12 10v6m-3-3h6',
  compose:
    'M10 4H5q-2 0-2 2v13q0 2 2 2h13q2 0 2-2v-5M9 15l1-4L19 2a1 1 0 0 1 1.5 0L22 3.5a1 1 0 0 1 0 1.4L13 14Zm7.5-10.5 3 3',
  search: 'M16.5 10.5a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0ZM15.3 15.3l5 5',
  check: 'M9 7a3 3 0 1 1-6 0 3 3 0 0 1 6 0ZM9 17a3 3 0 1 1-6 0 3 3 0 0 1 6 0Zm4-10h8m-8 10h8M5 7l1 1 3-4',
  undo: 'M8 5 3 10l5 5M3 10h11q7 0 7 8',
  redo: 'M16 5l5 5-5 5m5-5H10q-7 0-7 8',
  trash: 'M3.5 6h17M9 6V3h6v3M5.5 6l1 13q0 2 2 2h7q2 0 2-2l1-13m-8.5 4v7m4-7v7',
  image:
    'M5 4h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2V6q0-2 2-2ZM3 16l5-5 4.5 5 3-3L21 18M17 9a1.5 1.5 0 1 1-3 0 1.5 1.5 0 1 1 3 0Z',
  pin: 'M15 3l6 6-2 1-2 1-3 5-.3 3L5 10.3 8 10l5-3 1-2Zm-5.6 11.6L3 21',
  bullet: 'M4 6h.1M4 12h.1M4 18h.1M9 6h12M9 12h12M9 18h12',
  ordered: 'M3 6l1.5-1v5M3 15a1.7 1.7 0 1 1 3 1l-3 3h3M10 7h11M10 17h11',
  gear: 'm10 3 .5-1h3l.5 2 2.5 1.5 2-.5 2 2.6-1 2.4.7 2.4 1.3 1.4-1.3 3.3-2.6.1-2.2 1.7-.7 2.1-3.9.3-1.3-2.2-2.5-1.2-2.3.2-2-3.3 1.4-2V10l-1.3-2L5 5l2.5.4L10 4Zm5.4 9a3.4 3.4 0 1 1-6.8 0 3.4 3.4 0 1 1 6.8 0Z',
  back: 'M15 4l-8 8 8 8',
  x: 'M6 6l12 12M6 18 18 6',
  sun: 'M12 8a4 4 0 1 1 0 8 4 4 0 1 1 0-8ZM12 3v2m0 14v2M3 12h2m14 0h2M5.6 5.6 7 7m10 10 1.4 1.4M18.4 5.6 17 7M7 17l-1.4 1.4',
  moon: 'M20 13.5a8.5 8.5 0 1 1-9.5-9.5 7 7 0 0 0 9.5 9.5Z',
  theme: 'M12 3.5a8.5 8.5 0 1 1 0 17 8.5 8.5 0 1 1 0-17ZM12 3.5v17m0-12.5h7.2M12 12h8.2M12 16h7.2',
}
export function icon(name: string) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.setAttribute('viewBox', '0 0 24 24')
  svg.setAttribute('aria-hidden', 'true')
  const path = document.createElementNS(svg.namespaceURI, 'path')
  path.setAttribute('d', paths[name])
  svg.append(path)
  return svg
}
