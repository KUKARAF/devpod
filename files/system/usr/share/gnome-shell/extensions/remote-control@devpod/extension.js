import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {QuickToggle, SystemIndicator} from 'resource:///org/gnome/shell/ui/quickSettings.js';

const UNIT = 'lan-mouse.service';
const UNIT_PATH = '/org/freedesktop/systemd1/unit/lan_2dmouse_2eservice';
const SYSTEMD = 'org.freedesktop.systemd1';
const SYSTEMD_PATH = '/org/freedesktop/systemd1';
const MANAGER = 'org.freedesktop.systemd1.Manager';

function call(path, iface, method, params) {
    return new Promise((resolve, reject) => {
        Gio.DBus.session.call(SYSTEMD, path, iface, method, params, null,
            Gio.DBusCallFlags.NONE, -1, null, (bus, res) => {
                try {
                    resolve(bus.call_finish(res));
                } catch (e) {
                    reject(e);
                }
            });
    });
}

function unitCall(method) {
    call(SYSTEMD_PATH, MANAGER, method, new GLib.Variant('(ss)', [UNIT, 'replace']))
        .catch(e => Main.notifyError('Remote control', e.message));
}

// GsmInhibitorFlag: suspend (4) and session idle (8, which blanks and locks)
const INHIBIT_FLAGS = 4 | 8;

function sessionManager(method, params) {
    return new Promise((resolve, reject) => {
        Gio.DBus.session.call('org.gnome.SessionManager', '/org/gnome/SessionManager',
            'org.gnome.SessionManager', method, params, null,
            Gio.DBusCallFlags.NONE, -1, null, (bus, res) => {
                try {
                    resolve(bus.call_finish(res));
                } catch (e) {
                    reject(e);
                }
            });
    });
}

function uninhibit(cookie) {
    sessionManager('Uninhibit', new GLib.Variant('(u)', [cookie]))
        .catch(e => console.warn(`remote-control: ${e.message}`));
}

const Toggle = GObject.registerClass(
class RemoteControlToggle extends QuickToggle {
    _init() {
        super._init({title: 'Remote Control', iconName: 'input-mouse-symbolic'});

        this.connect('clicked', () => unitCall(this.checked ? 'StopUnit' : 'StartUnit'));

        // Keep the machine awake while on, but only on mains power.
        this._cookie = 0;
        this._inhibiting = false;
        this._destroyed = false;
        this._power = Gio.DBusProxy.new_for_bus_sync(Gio.BusType.SYSTEM,
            Gio.DBusProxyFlags.NONE, null, 'org.freedesktop.UPower',
            '/org/freedesktop/UPower', 'org.freedesktop.UPower', null);
        this._powerSignal = this._power.connect('g-properties-changed',
            () => this._updateInhibit());
        this.connect('notify::checked', () => this._updateInhibit());

        this._signal = Gio.DBus.session.signal_subscribe(SYSTEMD,
            'org.freedesktop.DBus.Properties', 'PropertiesChanged', UNIT_PATH,
            null, Gio.DBusSignalFlags.NONE, () => this._sync());
        // systemd only emits unit signals to subscribed clients
        call(SYSTEMD_PATH, MANAGER, 'Subscribe', null).catch(() => {});
        this._sync();
    }

    async _sync() {
        try {
            await call(SYSTEMD_PATH, MANAGER, 'LoadUnit', new GLib.Variant('(s)', [UNIT]));
            const reply = await call(UNIT_PATH, 'org.freedesktop.DBus.Properties', 'Get',
                new GLib.Variant('(ss)', ['org.freedesktop.systemd1.Unit', 'ActiveState']));
            const [state] = reply.recursiveUnpack();
            if (this._signal)
                this.checked = state === 'active' || state === 'activating';
        } catch (e) {
            console.warn(`remote-control: ${e.message}`);
        }
    }

    _wantsInhibit() {
        const onBattery = this._power.get_cached_property('OnBattery')?.unpack() ?? false;
        return !this._destroyed && this.checked && !onBattery;
    }

    async _updateInhibit() {
        // One request at a time; the state is rechecked once it returns.
        if (this._inhibiting)
            return;
        if (this._wantsInhibit() && !this._cookie) {
            this._inhibiting = true;
            try {
                const reply = await sessionManager('Inhibit', new GLib.Variant('(susu)',
                    ['remote-control', 0, 'Remote control is on', INHIBIT_FLAGS]));
                [this._cookie] = reply.deepUnpack();
            } catch (e) {
                console.warn(`remote-control: ${e.message}`);
                return;
            } finally {
                this._inhibiting = false;
            }
        }
        if (!this._wantsInhibit() && this._cookie) {
            uninhibit(this._cookie);
            this._cookie = 0;
        }
    }

    destroy() {
        this._destroyed = true;
        this._power.disconnect(this._powerSignal);
        if (this._cookie)
            uninhibit(this._cookie);
        this._cookie = 0;
        Gio.DBus.session.signal_unsubscribe(this._signal);
        this._signal = 0;
        super.destroy();
    }
});

export default class RemoteControlExtension extends Extension {
    enable() {
        this._indicator = new SystemIndicator();
        this._indicator.quickSettingsItems.push(new Toggle());
        Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
    }

    // Also runs when the screen locks (no "unlock-dialog" session mode), so
    // lan-mouse never outlives the session it was allowed in.
    disable() {
        unitCall('StopUnit');
        this._indicator.quickSettingsItems.forEach(item => item.destroy());
        this._indicator.destroy();
        this._indicator = null;
    }
}
