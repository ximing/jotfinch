const paths: Record<string, string> = {
  more: 'M6 6H6.1M18 6H18.1M6 18H6.1M18 18H18.1',
  history: 'M3 11a9 9 0 1 1 2 7M3 5v6h6m3-4v5l3 2',
  download: 'M12 3v12m-5-5 5 5 5-5M4 15v4q0 2 2 2h12q2 0 2-2v-4',
  copy: 'M9 8h10q2 0 2 2v9q0 2-2 2H9q-2 0-2-2v-9q0-2 2-2Zm-6 8V5q0-2 2-2h10',
  sidebar: 'M3 5H21M3 12H12M3 19H21M17 10L20 12L17 14Z',
  note: 'M6 2H18Q20 2 20 4V20Q20 22 18 22H6Q4 22 4 20V4Q4 2 6 2ZM8 7H16M8 12H16M8 17H13',
  folder: 'M2 6Q2 4 4 4H9L12 8H20Q22 8 22 10V18Q22 20 20 20H4Q2 20 2 18ZM10 5H17Q20 5 20 8',
  newFolder: 'M3 6q0-1.7 2-1.7h4l2.4 2.5H19q2 0 2 2v9q0 1.8-2 1.8H5q-2 0-2-2ZM12 10v6m-3-3h6',
  compose: 'M12 3V21M3 12H21',
  search: 'M16.5 10.5a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0ZM15.3 15.3l5 5',
  circle: 'M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z',
  check: 'M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12ZM7 12L11 16L17 9',
  undo: 'M9 3L3 9L9 15M4 9H14A6 6 0 0 1 14 21H11',
  redo: 'M15 3L21 9L15 15M20 9H10A6 6 0 0 0 10 21H13',
  trash: 'M3 6H21M9 6V5A3 3 0 0 1 15 5V6M5 8L6 20Q6 22 8 22H16Q18 22 18 20L19 8M10 10V18M14 10V18',
  image: 'M5 3H19Q22 3 22 6V18Q22 21 19 21H5Q2 21 2 18V6Q2 3 5 3ZM2 18L8 12L13 17L17 13L22 18M16 7A1.5 1.5 0 1 0 16.1 7Z',
  pin: 'M7 3H17M8 3L7 12L4 15V16H20V15L17 12L16 3M12 16V22',
  bullet: 'M8 5H21M8 12H21M8 19H21M3 5H4M3 12H4M3 19H4',
  ordered: 'M10 6H21M10 17H21M3 5L5 3V9M3 15C4 12 10 14 6 17L3 20H7',
  gear: 'm10 3 .5-1h3l.5 2 2.5 1.5 2-.5 2 2.6-1 2.4.7 2.4 1.3 1.4-1.3 3.3-2.6.1-2.2 1.7-.7 2.1-3.9.3-1.3-2.2-2.5-1.2-2.3.2-2-3.3 1.4-2V10l-1.3-2L5 5l2.5.4L10 4Zm5.4 9a3.4 3.4 0 1 1-6.8 0 3.4 3.4 0 1 1 6.8 0Z',
  back: 'M15 4L7 12L15 20',
  x: 'M5 5L19 19M19 5L5 19',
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
  if (name === 'more') path.setAttribute('stroke-width', '3.5')
  svg.append(path)
  return svg
}
