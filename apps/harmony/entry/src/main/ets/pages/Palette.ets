export interface Palette {
  bg: string
  card: string
  editor: string
  text: string
  muted: string
  accent: string
  soft: string
  line: string
  danger: string
  shadow: string
  glass: string
  selected: string
  frame: string
  highlight: string
}

const LIGHT: Palette = {
  bg: '#F0F1F3', card: '#FFFFFF', editor: '#FFFFFF', text: '#191B20', muted: '#60636A',
  accent: '#926600', soft: '#FFF2C4', line: '#DFE1E6', danger: '#BA3B2B', shadow: '#123D4756',
  glass: '#F8F9FB', selected: '#E8EAEE', frame: '#FFFFFF', highlight: '#FFE484'
}
const DARK: Palette = {
  bg: '#141517', card: '#232428', editor: '#191A1D', text: '#F5F5F6', muted: '#B6B8BF',
  accent: '#FFCF3C', soft: '#443819', line: '#37393E', danger: '#FF9287', shadow: '#45000000',
  glass: '#26272B', selected: '#38393F', frame: '#36383E', highlight: '#685515'
}

export function palette(dark: boolean): Palette {
  return dark ? DARK : LIGHT
}
