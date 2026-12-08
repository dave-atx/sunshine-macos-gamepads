import { beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('../../src_assets/common/assets/web/Navbar.vue', () => ({
  default: { template: '<div />' },
}))
vi.mock('../../src_assets/common/assets/web/fetch_utils', () => ({
  apiFetch: vi.fn(() => Promise.resolve({ status: 204 })),
}))

import { apiFetch } from '../../src_assets/common/assets/web/fetch_utils'
import Apps from '../../src_assets/common/assets/web/Apps.vue'

beforeEach(() => vi.clearAllMocks())

/**
 * @brief Construct editing state without invoking Bootstrap or the network.
 * @param {object} app Application JSON to edit.
 * @return {object} Context for editApp() and save().
 */
function editContext(app) {
  return {
    apps: [app],
    platform: 'windows',
    openEditModal: vi.fn(),
    $refs: { editModal: { querySelector: () => ({ scrollTop: 0 }) } },
    $t: key => key,
  }
}

describe('optional application fields', () => {
  const defaults = {
    'prep-cmd': [],
    detached: [],
    'exclude-global-prep-cmd': false,
    elevated: false,
    'auto-detach': true,
    'wait-all': true,
    'exit-timeout': 5,
    cmd: '',
    output: '',
    'working-dir': '',
    'image-path': '',
  }

  it.each([undefined, null])('defaults optional fields containing %s before editing and saving', value => {
    const app = { name: 'No cover' }
    if (value === null) {
      for (const key of Object.keys(defaults)) {
        app[key] = null
      }
    }
    const ctx = editContext(app)

    Apps.methods.editApp.call(ctx, 0)

    expect(ctx.editForm).toEqual({ name: 'No cover', index: 0, ...defaults })
    expect(() => Apps.methods.addPrepCmd.call(ctx)).not.toThrow()
    expect(() => Apps.methods.addDetached.call(ctx)).not.toThrow()
    expect(() => Apps.methods.save.call(ctx)).not.toThrow()
    expect(apiFetch).toHaveBeenCalledOnce()
    expect(Object.values(JSON.parse(apiFetch.mock.calls[0][1].body))).not.toContain(null)
  })

  it('preserves false, zero, and configured optional values', () => {
    const app = {
      name: 'Configured',
      ...defaults,
      'prep-cmd': [{ do: 'prepare', undo: 'restore', elevated: false }],
      detached: ['background'],
      'auto-detach': false,
      'wait-all': false,
      'exit-timeout': 0,
      cmd: 'launch --argument',
      output: '/logs/app.log',
      'working-dir': '/apps',
      'image-path': '/covers/cover.png',
    }
    const ctx = editContext(app)

    Apps.methods.editApp.call(ctx, 0)
    Apps.methods.save.call(ctx)

    expect(ctx.editForm).toEqual({ ...app, index: 0 })
    expect(JSON.parse(apiFetch.mock.calls[0][1].body)).toEqual({ ...app, index: 0 })
    expect(app).not.toHaveProperty('index')
  })
})

describe('display on macOS', () => {
  /**
   * @brief Edit an application on macOS, optionally change the display control, and save it.
   * @param {object} app Application JSON to edit.
   * @param {object} [control] Display control state to set before saving.
   * @return {object} The editing context after saving.
   */
  function editAndSave(app, control = {}) {
    const ctx = { ...editContext(app), platform: 'macos' }
    Apps.methods.editApp.call(ctx, 0)
    Object.assign(ctx, control)
    Apps.methods.save.call(ctx)
    return ctx
  }

  /**
   * @brief Get the application JSON the last save posted.
   * @return {object} The posted application.
   */
  function saved() {
    return JSON.parse(apiFetch.mock.calls[0][1].body)
  }

  it.each([
    [{}, 'default', 'wine'],
    [{ 'capture-apps': ['Game'] }, 'default', 'wine'],
    [{ display: 'physical' }, 'physical', 'wine'],
    [{ display: 'virtual' }, 'virtual', 'wine'],
    [{ display: 'virtual-move', 'capture-apps': ['wine', 'Steam'] }, 'virtual-move', 'wine, Steam'],
    [{ display: 'virtual-move' }, 'virtual-move', 'wine'],
    [{ display: 'sideways' }, 'default', 'wine'],
  ])('shows %j as %s', (fields, mode, custom) => {
    const ctx = editContext({ name: 'Game', ...fields })

    Apps.methods.editApp.call(ctx, 0)

    expect(ctx.displayMode).toBe(mode)
    expect(ctx.captureCustom).toBe(custom)
  })

  it.each(['physical', 'virtual'])('saves %s as the whole display', displayMode => {
    editAndSave({ name: 'Game', 'capture-apps': ['wine'] }, { displayMode })

    expect(saved().display).toBe(displayMode)
    expect(saved()).not.toHaveProperty('capture-apps')
  })

  it('saves virtual-move with its list', () => {
    editAndSave({ name: 'Game' }, { displayMode: 'virtual-move', captureCustom: ' Hades ,, com.example.game ,' })

    expect(saved().display).toBe('virtual-move')
    expect(saved()['capture-apps']).toEqual(['Hades', 'com.example.game'])
  })

  it('removes the display field and keeps an apps.json capture list for the default', () => {
    editAndSave({ name: 'Game', display: 'virtual', 'capture-apps': ['Game'] }, { displayMode: 'default' })

    expect(saved()).not.toHaveProperty('display')
    expect(saved()['capture-apps']).toEqual(['Game'])
  })

  it('round-trips an existing app unchanged', () => {
    editAndSave({ name: 'Game', display: 'virtual-move', 'capture-apps': ['wine', 'Steam'] })

    expect(saved().display).toBe('virtual-move')
    expect(saved()['capture-apps']).toEqual(['wine', 'Steam'])
  })

  it('refuses virtual-move without apps', () => {
    const ctx = editAndSave({ name: 'Game' }, { displayMode: 'virtual-move', captureCustom: ' , ' })

    expect(ctx.editFormError).toBe('apps.capture_custom_empty')
    expect(apiFetch).not.toHaveBeenCalled()
  })

  it('starts a new app on the settings', () => {
    const ctx = { ...editContext({ name: 'Unused' }), platform: 'macos', displayMode: 'virtual', captureCustom: 'x' }

    Apps.methods.newApp.call(ctx)

    expect(ctx.displayMode).toBe('default')
    expect(ctx.captureCustom).toBe('wine')
  })

  it('leaves the fields alone on other platforms', () => {
    const app = { name: 'Game', display: 'virtual-move', 'capture-apps': ['wine'] }
    const ctx = editContext(app)

    Apps.methods.editApp.call(ctx, 0)
    Object.assign(ctx, { displayMode: 'default' })
    Apps.methods.save.call(ctx)

    expect(saved().display).toBe('virtual-move')
    expect(saved()['capture-apps']).toEqual(['wine'])
  })

  it.each([
    [{ display: 'physical' }, 'apps.badge_display_physical'],
    [{ display: 'virtual' }, 'apps.badge_display_virtual'],
    [{ display: 'virtual-move' }, 'apps.badge_display_virtual_move'],
    [{}, null],
  ])('badges %j as %s', (app, key) => {
    expect(Apps.methods.displayBadge(app)).toBe(key)
  })

  it.each([
    ['enabled', true],
    ['On', true],
    [' true ', true],
    ['1', true],
    ['disabled', false],
    ['', false],
    [undefined, false],
  ])('reads virtual_display %j as %s', (value, expected) => {
    expect(Apps.methods.isEnabled(value)).toBe(expected)
  })
})
