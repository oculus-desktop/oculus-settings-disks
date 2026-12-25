test_model = executable(
    'test-model',
    model_sources + files('TestModel.vala'),
    dependencies: common_deps,
)
test('model', test_model, args: [meson.current_source_dir() / 'fixtures'])

test_view = executable(
    'test-view',
    ui_sources + files('TestView.vala'),
    config_vala,
    dependencies: ui_deps,
    build_by_default: false,
)
test('view', test_view, args: [meson.current_source_dir() / 'fixtures'], env: ['GSETTINGS_BACKEND=memory'])

python = find_program('python3')
test('helper', python, args: [files('test_helper.py')])

# For a throwaway virtual machine: the page's UDisks calls from a command line
executable(
    'disks-drive',
    model_sources + service_sources + files('Drive.vala'),
    dependencies: common_deps,
)
