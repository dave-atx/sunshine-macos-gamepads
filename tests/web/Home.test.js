import { mount, flushPromises } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'

vi.mock('../../src_assets/common/assets/web/Navbar.vue', () => ({
  default: { template: '<div />' },
}))
vi.mock('../../src_assets/common/assets/web/ResourceCard.vue', () => ({
  default: { template: '<div />' },
}))

import Home from '../../src_assets/common/assets/web/Home.vue'
import { RELEASES_API } from '../../src_assets/common/assets/web/sunshine_version.js'

async function mountHome(platform, {
  controller,
  notifyPreReleases,
  developmentVersion = true,
  licensed = true,
  serviceAvailable = true,
  gamepadDriver = 'virtualhid',
  permissions = [],
  latestTag = 'v2026.927.1200-gamepads',
  releases = [{ tag_name: 'v2026.927.1200-gamepads', prerelease: true }],
} = {}) {
  vi.stubGlobal('fetch', vi.fn(async url => {
    if (url === './api/config') {
      return { json: async () => ({ platform, controller, notify_pre_releases: notifyPreReleases, gamepad_driver: gamepadDriver, version: '2026.927.1200' }) }
    }
    if (url === './api/virtual-input/status') {
      return {
        json: async () => ({
          virtualhid: { installed: true, development_version: developmentVersion, version_compatible: true },
          vigembus: { installed: false, version_compatible: false },
        }),
      }
    }
    if (url === './api/permissions') {
      return { json: async () => ({ permissions }) }
    }
    if (url === './api/virtual-input/license') {
      return { json: async () => ({ licensed, service_available: serviceAvailable }) }
    }
    if (url === './api/logs') {
      return { text: async () => '' }
    }
    if (url === `${RELEASES_API}/latest`) {
      return { json: async () => ({ tag_name: latestTag, name: latestTag, html_url: 'https://example.com/release', body: 'Notes' }) }
    }
    if (url === RELEASES_API) {
      return { json: async () => releases }
    }
    throw new Error(`Unexpected fetch: ${url}`)
  }))

  const wrapper = mount(Home, {
    global: {
      mocks: { $t: key => key },
      stubs: { RouterLink: true },
    },
  })
  await flushPromises()
  return wrapper
}

afterEach(() => {
  vi.unstubAllGlobals()
})

describe("this fork's release check", () => {
  it('offers a newer release', async () => {
    const wrapper = await mountHome('macos', { latestTag: 'v2026.927.1201-gamepads' })

    expect(wrapper.text()).toContain('index.new_stable')
    expect(wrapper.text()).toContain('v2026.927.1201-gamepads')
    expect(wrapper.text()).not.toContain('index.version_latest')
    wrapper.unmount()
  })

  it('still checks the broker when there are no pre-releases', async () => {
    const wrapper = await mountHome('macos', { notifyPreReleases: 'enabled', releases: [] })

    expect(wrapper.text()).toContain('index.version_latest')
    expect(fetch).toHaveBeenCalledWith('./api/virtual-input/status')
    wrapper.unmount()
  })
})

describe('development broker home notice', () => {
  it('links to permission controls when macOS is missing required access', async () => {
    const wrapper = await mountHome('macos', { permissions: [
      { id: 'screen_recording', status: 'denied', required: true, verifiable: true },
      { id: 'notifications', status: 'denied', required: false, verifiable: true },
      { id: 'local_network', status: 'on_use', required: true, verifiable: false },
    ] })
    expect(wrapper.text()).toContain('index.permissions_missing_title')
    expect(wrapper.findAll('.alert-warning a, .alert-warning router-link-stub').length).toBeGreaterThan(0)
    wrapper.unmount()
  })

  it('links to permission guidance when Windows cannot access its config directory', async () => {
    const wrapper = await mountHome('windows', { permissions: [
      { id: 'config_directory', status: 'denied', required: true, verifiable: true },
    ] })
    expect(wrapper.text()).toContain('index.permissions_missing_title')
    wrapper.unmount()
  })

  it.each([['disabled', false], ['enabled', true]])('interprets %s pre-release notifications', async (setting, expected) => {
    const wrapper = await mountHome('windows', { notifyPreReleases: setting })
    expect(wrapper.vm.notifyPreReleases).toBe(expected)
    wrapper.unmount()
  })

  it.each(['windows', 'macos'])('shows the development card on %s', async platform => {
    const wrapper = await mountHome(platform)

    expect(fetch).toHaveBeenCalledWith('./api/virtual-input/status')
    expect(wrapper.get('.alert.my-4').text()).toContain('index.virtualhid_development_title')
    expect(wrapper.get('.alert.my-4').text()).toContain('index.virtualhid_development_desc')
    wrapper.unmount()
  })

  it('prioritizes a macOS license warning over the development card', async () => {
    const wrapper = await mountHome('macos', { licensed: false })

    expect(wrapper.get('.alert.my-4').text()).toContain('index.virtualhid_macos_license_title')
    expect(wrapper.get('.alert.my-4').text()).not.toContain('index.virtualhid_development_title')
    wrapper.unmount()
  })

  it('shows the macOS broker warning when the license service is unavailable', async () => {
    const wrapper = await mountHome('macos', { licensed: false, serviceAvailable: false })

    expect(wrapper.get('.alert.my-4').text()).toContain('index.virtualhid_broker_unavailable_title')
    expect(wrapper.get('.alert.my-4').text()).not.toContain('index.virtualhid_development_title')
    wrapper.unmount()
  })

  it('does not show a development card for a stable macOS broker', async () => {
    const wrapper = await mountHome('macos', { developmentVersion: false })

    expect(wrapper.find('.alert.my-4').exists()).toBe(false)
    wrapper.unmount()
  })

  it.each(['disabled', 'disable', 'false', 'no', 'OFF', '0', false, 0])('skips broker checks with controller set to %j', async controller => {
    const wrapper = await mountHome('windows', { controller, licensed: false })

    expect(wrapper.find('.alert.my-4').exists()).toBe(false)
    expect(fetch).not.toHaveBeenCalledWith('./api/virtual-input/status')
    expect(fetch).not.toHaveBeenCalledWith('./api/virtual-input/license')
    expect(fetch).toHaveBeenCalledWith('./api/logs')
    wrapper.unmount()
  })

  it.each([undefined, 'enabled', 'yes', '1'])('shows the Windows license warning with controller set to %s', async controller => {
    const wrapper = await mountHome('windows', { controller, licensed: false })

    expect(wrapper.get('.alert.my-4').text()).toContain('index.virtualhid_license_invalid_desc')
    wrapper.unmount()
  })

  it('does not show a broker card when gamepads are disabled', async () => {
    const wrapper = await mountHome('macos', { gamepadDriver: 'none' })

    expect(fetch).not.toHaveBeenCalledWith('./api/virtual-input/status')
    expect(fetch).not.toHaveBeenCalledWith('./api/virtual-input/license')
    expect(wrapper.find('.alert.my-4').exists()).toBe(false)
    wrapper.unmount()
  })
})
