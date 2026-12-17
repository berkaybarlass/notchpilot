export type AnaDurum = 'bos' | 'calisiyor' | 'izin' | 'bitti' | 'durdu'
export type Ana = {
  durum: AnaDurum
  arac?: string
  izinAraci?: string
  gorev?: string
  basladi?: number
  degisti: number
}

export type OturumDurumu = {
  durum: 'busy' | 'waiting' | 'idle'
  bekledigi?: string
}

export type AjanDurum = 'calisiyor' | 'izin' | 'bitti' | 'hata' | 'durdu'
export type Ajan = {
  id: string
  tur: string
  aciklama: string
  durum: AjanDurum
  arac?: string
  izinAraci?: string
  basladi: number
  bitti?: number
}

declare module 'claude-code' {
  interface PluginState {
    'notchpilot': {
      ana: Shaped<Ana>
      ajanlar: Shaped<Ajan[]>
      oturum: Shaped<OturumDurumu>
    }
  }
}
