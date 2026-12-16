test_model = executable(
    'test-model',
    model_sources + files('TestModel.vala'),
    dependencies: common_deps,
)
test('model', test_model, args: [meson.current_source_dir() / 'fixtures'])

python = find_program('python3')
test('helper', python, args: [files('test_helper.py')])

# For a throwaway virtual machine: the page's UDisks calls from a command line
executable(
    'disks-drive',
    model_sources + service_sources + files('Drive.vala'),
    dependencies: common_deps,
)
