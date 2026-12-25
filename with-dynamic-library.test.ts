import { addDynamicLibrary } from './with-dynamic-library';

const podfile = `target 'DiveMind' do
  use_expo_modules!

  post_install do |installer|
    react_native_post_install(installer)
  end
end
`;

describe('libdivecomputer on iPhone', () => {
  it('ships as a dynamic framework, apart from the app', () => {
    const result = addDynamicLibrary(podfile);
    expect(result).toContain("target.name == 'LibDiveComputer'");
    expect(result).toContain('Pod::BuildType.dynamic_framework');
    expect(result.indexOf('pre_install do')).toBeLessThan(result.indexOf('post_install do'));
  });

  it('is added once', () => {
    const once = addDynamicLibrary(podfile);
    expect(addDynamicLibrary(once)).toBe(once);
  });

  it.each([
    ['another pre_install hook is there', podfile.replace('  use_expo_modules!', '  pre_install do |installer|\n  end')],
    ['the Podfile no longer has the expected shape', "target 'DiveMind' do\nend\n"],
  ])('stops the build when %s', (_name, content) => {
    expect(() => addDynamicLibrary(content)).toThrow();
  });
});
