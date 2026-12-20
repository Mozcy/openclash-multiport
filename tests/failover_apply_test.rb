# End-to-end apply/rollback with a private runtime YAML and fake kernel.
require_relative '../backend/openclash_proxy_multiport'
module OCMultiport
  remove_const(:ROOT)
  remove_const(:STORE)
  ROOT = File.join(__dir__, ".installer-apply-#{Process.pid}")
  STORE = File.join(ROOT,'store.json')
  class << self
    def runtime_path; File.join(ROOT,'runtime.yaml'); end
    def local_ips; ['192.0.2.1']; end
    def listening?(*); true; end
    def endpoints; []; end
    def capture(*args, **options)
      raise unless args[1] == '-t' && options[:environment] == CORE_ENV && File.file?(args.last)
      ['', '', Struct.new(:success?).new(true)]
    end
    def api(_, method, endpoint, body=nil, *)
      if method == 'PUT'
        raise unless endpoint == '/configs?force=true' && body['path'] == runtime_path
        $reloads += 1
        return {}
      end
      raise unless endpoint == '/proxies'
      live = {'A'=>{},'B'=>{},'C'=>{}}
      Array(read_yaml(runtime_path)['proxy-groups']).each do |g|
        live[g['name']] = {'now'=>g['proxies'].last, 'all'=>g['proxies']} unless $ignore
      end
      {'proxies'=>live}
    end
  end
end

def rejected
  yield
  raise 'unexpected success'
rescue OCMultiport::Failure
end
mp = OCMultiport
Dir.mkdir(mp::ROOT)
begin
  $reloads = 0
  entry = {'id'=>'mp_x','host'=>'192.0.2.1','port'=>17893,'node'=>'A',
           'username'=>'fixture','password'=>'fixture','enabled'=>true}
  config = {'proxies'=>%w[A B C].map { |n| {'name'=>n, 'type'=>'ss'} }}
  mp.atomic(mp.runtime_path, YAML.dump(config))
  legacy = mp.apply('entries'=>[entry], 'revision'=>0)
  raise unless legacy['groups'] == [] && legacy['revision'] == 1
  request = {'entries'=>[entry.merge('failover'=>'fg_1')], 'revision'=>1,
             'groups'=>[{'id'=>'fg_1','name'=>'Shared','nodes'=>['B']}]}
  current = mp.apply(request)
  raise unless current['selected']['mp_x'] == 'B'
  raise unless mp.delay_target(config, current['entries'].first)['name'] == 'B'
  rejected { mp.apply(request) }
  request['revision'] = 2
  request['settings'] = mp::DEFAULTS.merge('idle'=>90)
  mp.apply(request)
  raise unless $reloads == 2 && mp.saved['settings']['idle'] == 90
  request['revision'] = 3
  before = File.binread(mp.runtime_path)
  $ignore = true
  request['groups'].first['nodes'] << 'C'
  rejected { mp.apply(request) }
  raise unless $reloads == 4 && mp.saved['revision'] == 3 && File.binread(mp.runtime_path) == before
  puts 'PASS: apply, revision, real YAML round-trip, current delay target, settings-only save and rollback'
ensure
  [mp::STORE,mp.runtime_path].each { |path| File.unlink(path) if File.file?(path) }
  Dir.rmdir(mp::ROOT)
end
