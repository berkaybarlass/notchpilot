import { expect, test } from 'claude-code/testing'

const ENV = {
  CLAUDE_CODE_SESSION_ID: 'oturum-1',
  CLAUDE_PID: '42',
  CLAUDE_PROJECT_DIR: '/proje',
  CLAUDE_PLUGIN_DATA: '/ev/.claude/plugins/data/notchpilot',
}

test('ekranda bir şey açmaz, izin isteğini çentik dosyasına yazar', async ($, on) => {
  const yazilan: string[] = []
  const acilan: string[] = []
  const kapanan: string[] = []
  // Testte motorun yerine geçen cevaplar; türleri gevşek tutuldu.
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const sahte = on as any
  sahte('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  sahte('clock.every', () => ({ value: undefined }))
  sahte('ui.status', () => ({ value: undefined }))
  sahte('ui.open', (_: unknown, e: { id: string }) => (acilan.push(e.id), { value: { isPlaced: true } }))
  sahte('ui.close', (_: unknown, e: { id: string }) => (kapanan.push(e.id), { value: undefined }))
  sahte('process.hookEnv', () => ({ value: ENV }))
  sahte('fs.write', (_: unknown, e: Record<string, unknown>) => (yazilan.push(JSON.stringify(e)), { value: undefined }))
  sahte('fs.rename', () => ({ value: undefined }))
  sahte('agent.spawn', () => ({ model: 'test', agentId: 'a1' }))
  sahte('classic.PermissionRequest', () => ({}))

  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await $.agent.spawn({ prompt: 'Siteyi tara', description: 'Siteyi tara', subagentType: 'Explore' } as never)
  // Yazma arka planda; birkaç tur motorla konuşunca tamamlanır.
  for (let k = 0; k < 20 && !yazilan.some(y => y.includes('git push')); k++) {
    await $.classic.PermissionRequest({ tool_name: 'Bash', tool_input: { command: 'git push' }, agent_id: 'a1' })
  }

  expect(acilan.length).toBe(0)
  expect(kapanan.length).toBe(0)
  expect(yazilan.some(y => y.includes('git push') && y.includes('izin'))).toBe(true)
})

test('çentikten gelen cevap izin kararına dönüşür, sahte dinleyiciye sorulmaz', async ($, on) => {
  const APP = '/ev/Applications/NotchPilot.app/Contents/MacOS/NotchPilot\n'
  let karar: Record<string, unknown> = { karar: 'izin' }
  let surec = APP
  let sorulan = 0
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const sahte = on as any
  sahte('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  sahte('clock.every', () => ({ value: undefined }))
  sahte('ui.status', () => ({ value: undefined }))
  sahte('ui.close', () => ({ value: undefined }))
  sahte('process.hookEnv', () => ({ value: ENV }))
  sahte('fs.write', () => ({ value: undefined }))
  sahte('fs.rename', () => ({ value: undefined }))
  sahte('classic.PermissionRequest', () => ({}))
  sahte('process.run', (_: unknown, e: { argv: string[] }) => ({ value: { exitCode: 0, stdout: e.argv[0] === 'lsof' ? '77\n' : surec, stderr: '' } }))
  sahte('http.fetch', (_: unknown, e: { url: string }) => {
    if (!e.url.endsWith('/izin')) return { deny: 'kapalı' }
    sorulan++
    return { value: { status: 200, ok: true, headers: {}, text: JSON.stringify(karar) } }
  })
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  const kural = { type: 'addRules', behavior: 'allow', destination: 'localSettings', rules: [{ toolName: 'Bash', ruleContent: 'git push:*' }] }
  const sor = (tool_name: string, tool_input: unknown) => $.classic.PermissionRequest({ tool_name, tool_input, permission_suggestions: [kural] } as never)

  expect((await sor('Bash', { command: 'git push' })).decision).toEqual({ behavior: 'allow', updatedInput: { command: 'git push' } })
  karar = { karar: 'oturum' }
  expect((await sor('Bash', { command: 'git push' })).decision).toEqual({ behavior: 'allow', updatedInput: { command: 'git push' }, updatedPermissions: [{ ...kural, destination: 'session' }] })
  karar = { karar: 'ret' }
  expect((await sor('Bash', { command: 'git push' })).decision?.behavior).toBe('deny')
  karar = { karar: 'cevap', cevaplar: { 'Hangisi?': 'A' } }
  expect((await sor('AskUserQuestion', { questions: [] })).decision).toEqual({ behavior: 'allow', updatedInput: { questions: [], answers: { 'Hangisi?': 'A' } } })
  karar = { karar: 'iptal' }
  expect((await sor('Bash', { command: 'git push' })).decision).toBeUndefined()
  expect(sorulan).toBe(5)

  surec = '/tmp/baska-surec\n'
  karar = { karar: 'izin' }
  expect((await sor('Bash', { command: 'git push' })).decision).toBeUndefined()
  expect(sorulan).toBe(5)

  // Aynı adla başka klasöre konmuş kopya da onay veremez.
  surec = '/tmp/sahte/Applications/NotchPilot.app/Contents/MacOS/NotchPilot\n'
  expect((await sor('Bash', { command: 'git push' })).decision).toBeUndefined()
  expect(sorulan).toBe(5)
})
