import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Ajan, AjanDurum, Ana, AnaDurum, OturumDurumu } from '../types'

// Ekranda bir şey göstermez. Durumu NotchPilot uygulaması için dosyaya yazar; çentikten
// yazılan prompt'u oturuma verir, izin sorusunu çentiğe de sorar (ilk cevap veren kazanır).
const KALP_ATISI_MS = 5000

// Canlı aracı yalnız bu araçlarda izleriz: web arama/getirme ve MCP araçlarını
// sarmak onların arka plana geçmesini ve canlı çıktısını kapatır.
const IZLENEN_ARAC = /^(?!WebFetch$|WebSearch$|mcp__)/

const ana = atom({ plugin: 'notchpilot', key: 'ana' } as const, { durum: 'bos', degisti: 0 } as Ana, { shape: 'ana-1' })
const ajanlar = atom({ plugin: 'notchpilot', key: 'ajanlar' } as const, [] as Ajan[], { shape: 'ajanlar-1' })
const oturum = atom({ plugin: 'notchpilot', key: 'oturum' } as const, { durum: 'idle' } as OturumDurumu, {
  shape: 'oturum-1',
})

type $T = EngineInterface

// ---------- yardımcılar ----------

const kisalt = (s: string, n = 46) => (s.length > n ? s.slice(0, n - 1) + '…' : s)

function aracOzeti(tool: string, girdi: Record<string, unknown>): string {
  const ad = tool.startsWith('mcp__') ? tool.split('__').slice(2).join('__') || tool : tool
  for (const alan of ['description', 'file_path', 'pattern', 'url', 'query', 'skill', 'command', 'prompt']) {
    const deger = girdi[alan]
    if (typeof deger !== 'string' || deger.trim() === '') continue
    const metin = alan === 'file_path' ? deger.split('/').pop() ?? deger : deger
    return `${ad} · ${kisalt(metin.replace(/\s+/g, ' ').trim())}`
  }
  return ad
}

const surerMi = (d: AjanDurum) => d === 'calisiyor' || d === 'izin'

// ---------- çentik uygulaması için dışa aktarma ----------
// Her oturum durumunu ~/.claude/notchpilot/oturumlar/<oturum>.json dosyasına yazar;
// NotchPilot uygulaması bu klasörü okur.

let disariYol: string | undefined
let soket = ''
let uygulamaYolu = '' // ~/Applications/NotchPilot.app'ın tam yolu; soketi yalnız o dinleyebilir
let oturumId = ''
let claudePid = 0
let calismaKlasoru = ''
let yaziyor = false
let bekleyen = false

async function disaAktarHazirla($: $T, cwd: string) {
  const env = await $.process.hookEnv()
  oturumId = env.CLAUDE_CODE_SESSION_ID ?? ''
  claudePid = Number(env.CLAUDE_PID ?? 0)
  calismaKlasoru = env.CLAUDE_PROJECT_DIR || cwd
  const veri = env.CLAUDE_PLUGIN_DATA ?? ''
  const i = veri.indexOf('/.claude/')
  if (!oturumId || i < 0) return
  const kok = `${veri.slice(0, i)}/.claude/notchpilot`
  disariYol = `${kok}/oturumlar/${oturumId}.json`
  soket = `${kok}/notchpilot.sock`
  uygulamaYolu = `${veri.slice(0, i)}${UYGULAMA}`
}

async function disaAktar($: $T) {
  if (!disariYol) return
  if (yaziyor) {
    bekleyen = true
    return
  }
  yaziyor = true
  try {
    do {
      bekleyen = false
      const veri = {
        v: 1,
        oturum: oturumId,
        pid: claudePid,
        klasor: calismaKlasoru,
        ana: await read($, ana),
        ajanlar: (await read($, ajanlar)).slice(-12),
        oturumDurumu: await read($, oturum),
        guncellendi: Date.now(),
      }
      const gecici = `${disariYol}.tmp`
      await $.fs.write(gecici, JSON.stringify(veri))
      await $.fs.rename(gecici, disariYol)
    } while (bekleyen)
  } catch {
    // yazılamazsa çentik bu oturumu göremez; oturum etkilenmez
  } finally {
    yaziyor = false
  }
}

async function anaYaz($: $T, fn: (a: Ana) => Ana) {
  await update($, ana, a => ({ ...fn(a), degisti: Date.now() }))
  void disaAktar($)
}

async function ajanYaz($: $T, id: string, fn: (x: Ajan) => Ajan): Promise<Ajan | undefined> {
  let bulunan: Ajan | undefined
  await update($, ajanlar, liste =>
    liste.map(x => {
      if (x.id !== id) return x
      bulunan = fn(x)
      return bulunan
    }),
  )
  void disaAktar($)
  return bulunan
}

async function ajanBitir($: $T, id: string, durum: AjanDurum) {
  return ajanYaz($, id, x =>
    surerMi(x.durum) ? { ...x, durum, arac: undefined, izinAraci: undefined, bitti: Date.now() } : x,
  )
}

async function izinBitti($: $T, agentId: string | undefined) {
  if (agentId === undefined) {
    const a = await read($, ana)
    if (a.durum === 'izin') await anaYaz($, x => ({ ...x, durum: 'calisiyor', izinAraci: undefined }))
    return
  }
  await ajanYaz($, agentId, x => (x.durum === 'izin' ? { ...x, durum: 'calisiyor', izinAraci: undefined } : x))
}

// ---------- çentikten prompt ve izin cevabı ----------
// Uygulama bir Unix soketinde dinler. Onay dosyadan okunmaz: dosyaya her süreç yazabilir.

// Ev klasörüne göre: build.sh uygulamayı ~/Applications altına kurar.
const UYGULAMA = '/Applications/NotchPilot.app/Contents/MacOS/NotchPilot'
const EN_UZUN_DETAY = 20000

type Karar = { karar?: 'izin' | 'oturum' | 'ret' | 'cevap' | 'iptal'; not?: string; cevaplar?: Record<string, string> }
type Istek = { id: string; agentId?: string; ozet: string }

const istekler = new Map<string, Istek>()
let istekSayaci = 0
let dinliyor = false
let etkilesimli = false // -p oturumunda çentiğe soru sorulmaz

async function centige<T>($: $T, yol: string, govde: unknown, timeoutMs: number): Promise<T | undefined> {
  if (!soket) return undefined
  try {
    const r = await $.http.fetch(`http://centik${yol}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(govde),
      socketPath: soket,
      timeoutMs,
    })
    return r.ok ? (JSON.parse(r.text) as T) : undefined
  } catch {
    return undefined // uygulama kapalı
  }
}

/** Soketi dinleyen gerçekten NotchPilot mi? Başka bir süreç onun yerine onay veremesin, prompt yazamasın.
 *  Yol tam eşleşmeli: yalnız "…/Applications/NotchPilot.app/…" ile bitmesi yetmez, başka klasöre konan kopya geçemez. */
async function uygulamaDinliyor($: $T): Promise<boolean> {
  if (!uygulamaYolu) return false
  try {
    const { stdout } = await $.process.run(['lsof', '-t', soket], { timeoutMs: 4000 })
    const pidler = stdout.split('\n').filter(Boolean)
    if (pidler.length === 0) return false
    const ps = await $.process.run(['ps', '-o', 'comm=', '-p', pidler.join(',')], { timeoutMs: 4000 })
    const yollar = ps.stdout.split('\n').filter(Boolean)
    return yollar.length > 0 && yollar.every(y => y.trim() === uygulamaYolu)
  } catch {
    return false
  }
}

/** Uygulamayı dinler; çentikte yazılan prompt'u oturuma verir. */
async function promptlariDinle($: $T) {
  if (dinliyor || !soket) return
  dinliyor = true
  try {
    for (;;) {
      // Prompt kullanıcı adına gönderilir: soketi başka bir süreç açtıysa dinlenmez.
      if (!(await uygulamaDinliyor($))) return
      const r = await centige<{ prompt?: string }>($, '/bekle', { oturum: oturumId }, 40000)
      if (!r) return // uygulama kapalı; sonraki kalp atışında yeniden denenir
      if (r.prompt) void $.prompt.submit({ text: r.prompt, asUser: true }).catch(() => undefined)
    }
  } finally {
    dinliyor = false
  }
}

function detayMetni(tool: string, g: Record<string, unknown>): string {
  const s = (k: string) => (typeof g[k] === 'string' ? (g[k] as string) : '')
  const satirlar = (isaret: string, metin: string) => metin.split('\n').map(x => isaret + x).join('\n')
  if (tool === 'Bash') return s('command')
  if (tool === 'Edit') return `${s('file_path')}\n${satirlar('- ', s('old_string'))}\n${satirlar('+ ', s('new_string'))}`
  if (tool === 'Write') return `${s('file_path')}\n${satirlar('+ ', s('content'))}`
  if (tool === 'ExitPlanMode') return s('plan')
  return JSON.stringify(g, null, 2)
}

/** İzin sorusu başka yerden (terminal) cevaplandı: çentikteki kartı kaldırır. */
function istegiKapat($: $T, uyan: (i: Istek) => boolean) {
  for (const i of [...istekler.values()]) {
    if (!uyan(i)) continue
    istekler.delete(i.id)
    void centige($, '/iptal', { id: i.id }, 4000)
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    $.ui.status(undefined)
    await disaAktarHazirla($, e.cwd).catch(() => undefined)
    etkilesimli = e.isInteractive
    $.clock.every(KALP_ATISI_MS, () => {
      void disaAktar($)
      if (etkilesimli) void promptlariDinle($)
    })
    if (etkilesimli) void promptlariDinle($)
    void disaAktar($)

    return next(e)
  })

  on('session.end', async ($, e, next) => {
    if (disariYol) await $.fs.remove(disariYol).catch(() => undefined)

    return next(e)
  })

  on('session.state', async ($, e, next) => {
    const onceki = await read($, oturum)
    await update($, oturum, () => ({ durum: e.status, bekledigi: e.waitingFor }))
    if (onceki.durum === 'waiting' && e.status !== 'waiting') istegiKapat($, () => true)
    void disaAktar($)

    return next(e)
  })

  // --- ana oturum ---
  on('turn.start', async ($, e, next) => {
    const r = await next(e)
    if (e.agentId === undefined) {
      const gorev = e.text.trim() ? kisalt(e.text.replace(/\s+/g, ' ').trim(), 110) : undefined
      await anaYaz($, a => ({ durum: 'calisiyor', gorev: gorev ?? a.gorev, basladi: Date.now(), degisti: 0 }))
    } else {
      await ajanYaz($, e.agentId, x => (surerMi(x.durum) ? x : { ...x, durum: 'calisiyor', bitti: undefined }))
    }

    return r
  })

  on('turn.complete', async ($, e, next) => {
    const r = await next(e)
    if (e.agentId === undefined) {
      const durum: AnaDurum = e.reason === 'answer' ? 'bitti' : 'durdu'
      istegiKapat($, () => true)
      await anaYaz($, a => ({ ...a, durum, arac: undefined, izinAraci: undefined }))
    }

    return r
  })

  // --- alt ajanlar ---
  on('agent.spawn', async ($, e, next) => {
    const r = await next(e)
    if (!r.deny && r.agentId) {
      const yeni: Ajan = {
        id: r.agentId,
        tur: e.subagentType,
        aciklama: kisalt(e.description || e.prompt, 60),
        durum: 'calisiyor',
        basladi: Date.now(),
      }
      await update($, ajanlar, liste => {
        const kalan = liste.filter(x => x.id !== yeni.id)
        const bitenler = kalan.filter(x => !surerMi(x.durum))
        const fazla = Math.max(0, kalan.length + 1 - 30)
        const atilacak = new Set(bitenler.slice(0, fazla).map(x => x.id))
        return [...kalan.filter(x => !atilacak.has(x.id)), yeni]
      })
      void disaAktar($)
    }

    return r
  })

  on('agent.report', async ($, e, next) => {
    const r = await next(e)
    const durum: AjanDurum = e.status === 'completed' ? 'bitti' : e.status === 'failed' ? 'hata' : 'durdu'
    await ajanBitir($, e.agentId, durum)

    return r
  })

  on('classic.SubagentStop', async ($, e, next) => {
    const r = await next(e)
    if (e.agent_id) await ajanBitir($, e.agent_id, 'bitti')

    return r
  })

  // --- araçlar ve izinler ---
  on('tool.call', { tool: IZLENEN_ARAC }, async ($, e, next) => {
    const ozet = aracOzeti(String(e.tool), e as unknown as Record<string, unknown>)
    if (e.agentId === undefined) await anaYaz($, a => ({ ...a, arac: ozet }))
    else await ajanYaz($, e.agentId, x => (surerMi(x.durum) ? { ...x, arac: ozet } : x))
    const sonuc = await next(e)
    await izinBitti($, e.agentId)

    return sonuc
  })

  on('tool.run', { tool: IZLENEN_ARAC }, async ($, e, next) => {
    const ozet = aracOzeti(String(e.tool), e as unknown as Record<string, unknown>)
    istegiKapat($, i => i.agentId === e.agentId && i.ozet === ozet)
    await izinBitti($, e.agentId)

    return next(e)
  })

  on('classic.PermissionRequest', async ($, e, next) => {
    const r = await next(e)
    if (r.decision) return r // bir ayar kancası kendisi karar verdi, soru çıkmayacak
    const girdi = (e.tool_input ?? {}) as Record<string, unknown>
    const ozet = aracOzeti(e.tool_name, girdi)
    const liste = await read($, ajanlar)
    const ajan = e.agent_id ? liste.find(x => x.id === e.agent_id) : undefined
    if (ajan) await ajanYaz($, ajan.id, x => ({ ...x, durum: 'izin', izinAraci: ozet }))
    else await anaYaz($, a => ({ ...a, durum: 'izin', izinAraci: ozet }))

    if (!etkilesimli || !(await uygulamaDinliyor($))) return r
    // "Bu oturumda hep": terminaldeki kalıcı seçeneğin aynısı, ama yalnız bu oturum için.
    const oneriler = (e.permission_suggestions ?? []).filter(
      o => (o.type === 'addRules' && o.behavior === 'allow') || o.type === 'addDirectories',
    )
    const detay = detayMetni(e.tool_name, girdi)
    const istek: Istek = { id: `${oturumId}:${++istekSayaci}`, agentId: e.agent_id, ozet }
    istekler.set(istek.id, istek)
    const cevap = await centige<Karar>(
      $,
      '/izin',
      {
        id: istek.id,
        oturum: oturumId,
        klasor: calismaKlasoru,
        ajan: ajan?.tur,
        arac: e.tool_name,
        aciklama: typeof girdi.description === 'string' ? girdi.description : undefined,
        detay: detay.slice(0, EN_UZUN_DETAY),
        kesik: detay.length > EN_UZUN_DETAY,
        oturumKurali: oneriler
          .flatMap(o => {
            if (o.type === 'addDirectories') return o.directories.map(k => `${k} klasörüne erişim`)
            return o.type === 'addRules' ? o.rules.map(k => (k.ruleContent ? `${k.toolName}(${k.ruleContent})` : k.toolName)) : []
          })
          .join(', '),
        sorular: e.tool_name === 'AskUserQuestion' ? girdi.questions : undefined,
      },
      600000,
    )
    istekler.delete(istek.id)

    switch (cevap?.karar) {
      case 'izin':
        return { ...r, decision: { behavior: 'allow', updatedInput: girdi } }
      case 'oturum':
        return {
          ...r,
          decision: {
            behavior: 'allow',
            updatedInput: girdi,
            updatedPermissions: oneriler.map(o => ({ ...o, destination: 'session' as const })),
          },
        }
      case 'cevap':
        return { ...r, decision: { behavior: 'allow', updatedInput: { ...girdi, answers: cevap.cevaplar ?? {} } } }
      case 'ret':
        return { ...r, decision: { behavior: 'deny', message: cevap.not || 'Kullanıcı bu isteği NotchPilot üzerinden reddetti.' } }
      default:
        return r // terminalde cevaplandı, süre doldu ya da uygulama kapandı
    }
  })

  on('classic.PostToolUse', async ($, e, next) => {
    const r = await next(e)
    await izinBitti($, e.agent_id)

    return r
  })

  on('classic.PostToolUseFailure', async ($, e, next) => {
    const r = await next(e)
    await izinBitti($, e.agent_id)

    return r
  })

  on('classic.PermissionDenied', async ($, e, next) => {
    const r = await next(e)
    await izinBitti($, e.agent_id)

    return r
  })
}
