project(
    'com.oculusdesktop.settings.disks',
    'vala', 'c',
    version: '27.0',
    meson_version: '>= 0.61'
)

i18n = import('i18n')

prefix = get_option('prefix')
libexecdir = prefix / get_option('libexecdir')
datadir = prefix / get_option('datadir')

add_project_arguments(
    '-DGETTEXT_PACKAGE="@0@"'.format(meson.project_name()),
    '-DG_LOG_DOMAIN="oculus-settings-disks"',
    language: 'c'
)

# Gettext for the sources shared with the tests and the preview
add_project_arguments('-include', 'glib/gi18n-lib.h', language: 'c')

config = configuration_data()
config.set_quoted('LOCALEDIR', prefix / get_option('localedir'))
config.set_quoted('GETTEXT_PACKAGE', meson.project_name())
config.set_quoted('HELPER_PATH', libexecdir / 'oculus-disks-helper')
config_vala = configure_file(input: 'src/Config.vala.in', output: 'Config.vala', configuration: config)

common_deps = [
    dependency('glib-2.0', version: '>=2.74'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
]

model_sources = files(
    'src/Model/Filesystems.vala',
    'src/Model/HomeSize.vala',
    'src/Model/Layout.vala',
    'src/Model/Live.vala',
    'src/Model/Objects.vala',
    'src/Model/Parser.vala',
    'src/Model/Proposal.vala',
    'src/Model/Protection.vala',
)

# The UDisks calls, shared with the command line driver in tests/
service_sources = files('src/Services/UDisks.vala')

ui_sources = model_sources + service_sources + files(
    'src/Dialogs/FormDialog.vala',
    'src/Dialogs/LayoutDraft.vala',
    'src/Dialogs/VolumeForm.vala',
    'src/Services/Helper.vala',
    'src/Services/Home.vala',
    'src/Views/Actions.vala',
    'src/Views/DisksView.vala',
    'src/Views/DrivePage.vala',
    'src/Views/ListRow.vala',
    'src/Views/PartitionBar.vala',
)

switchboard_dep = dependency('orbylissettings')
ui_deps = common_deps + [
    dependency('gtk4', version: '>=4.14'),
    dependency('granite-9', version: '>=9.0.0'),
    dependency('json-glib-1.0'),
    dependency('gee-0.8'),
    switchboard_dep,
]

plugsdir = switchboard_dep.get_variable(
    pkgconfig: 'plugsdir',
    pkgconfig_define: ['libdir', prefix / get_option('libdir')]
)

shared_module(
    'disks',
    ui_sources + files('src/Plug.vala'),
    config_vala,
    dependencies: ui_deps,
    install: true,
    install_dir: plugsdir / 'hardware'
)

executable('disks-preview', ui_sources + files('src/Preview.vala'), config_vala, dependencies: ui_deps, install: false)

install_data('data/icons/oculus-drive-nvme.svg', 'data/icons/oculus-drive-usb.svg',
    install_dir: datadir / 'icons' / 'hicolor' / 'scalable' / 'devices'
)
install_data('helper/oculus-disks-helper', install_dir: libexecdir, install_mode: 'rwxr-xr-x')

i18n.merge_file(
    input: 'data/com.oculusdesktop.disks.policy.in',
    output: 'com.oculusdesktop.disks.policy',
    po_dir: 'po',
    install: true,
    install_dir: datadir / 'polkit-1' / 'actions'
)

subdir('po')
subdir('tests')
