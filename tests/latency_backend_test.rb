# Run with: ruby tests/latency_backend_test.rb
# Only OS/network boundaries are replaced; production routing/parsing runs.
require_relative '../backend/openclash_proxy_multiport'

def check(value, message)
  raise message unless value
end

def conflict
  begin
    yield
  rescue OCMultiport::Conflict
    return
  end
  raise 'expected configuration/selection conflict'
end

module FixtureFile
  def binread(path, *args)
    return $fixture[:generation].to_s if path == '/fixture.yaml'
    super
  end
end
File.singleton_class.prepend(FixtureFile)

module OCMultiport
  class << self
    def saved; Marshal.load(Marshal.dump($fixture[:saved])); end
    def runtime_path; '/fixture.yaml'; end
    def read_yaml(*); Marshal.load(Marshal.dump($fixture[:config])); end
    def local_ips; ['192.0.2.1']; end
    def listening?(*); !$fixture[:not_listening]; end
    def api(config, method, endpoint, body=nil, timeout=20)
      $fixture[:api_calls] << [method, endpoint, timeout]
      case endpoint
      when '/configs' then {'mode'=>$fixture[:mode]}
      when '/proxies' then {'proxies'=>Marshal.load(Marshal.dump($fixture[:live]))}
      else
        raise 'unexpected API endpoint' unless endpoint.include?('/delay?')
        raise Failure, 'mock timeout' if $fixture[:node_failure]
        $fixture[:live]['Choice']['now'] = 'Other' if $fixture[:switch_node]
        $fixture[:generation] += 1 if $fixture[:change_config]
        {'delay'=>170}
      end
    end
    def capture(*args, **options)
      raise 'native delay must not launch entry curl'
    end
  end
end

def reset_fixture
  entry = {'id'=>'mp_one', 'host'=>'192.0.2.1', 'port'=>17893, 'node'=>'Choice',
           'username'=>'User', 'password'=>'Fixture:Secret', 'enabled'=>true}
  $fixture = {
    saved: {'revision'=>7, 'entries'=>[entry]}, generation: 0, mode: 'global',
    config: {'mixed-port'=>7893, 'authentication'=>['Default:FixtureDefault'], 'listeners'=>OCMultiport.listeners([entry])},
    live: {'GLOBAL'=>{'now'=>'Choice'}, 'Choice'=>{'now'=>'新加坡 / A'},
           '新加坡 / A'=>{'type'=>'Vmess'}, 'Other'=>{'type'=>'Vmess'}, 'DIRECT'=>{'type'=>'Direct'}},
    api_calls: [], curl_calls: []
  }
  {'id'=>'mp_one', 'host'=>'192.0.2.1', 'revision'=>7}
end

request = reset_fixture
node = OCMultiport.delay(request)
check(node['delay'] == 170 && node['node'] == '新加坡 / A', 'resolve selected node')
check($fixture[:curl_calls].empty?, 'no entry curl')
endpoint = $fixture[:api_calls].find { |c| c[1].include?('/delay?') }[1]
check(endpoint.include?(OCMultiport.url_component('新加坡 / A')) && endpoint.end_with?('&timeout=5000'), 'panel parameters')
check(endpoint.include?(OCMultiport.url_component(OCMultiport::DELAY_URL)), 'Google 204 URL')
check(!node.key?('elapsed') && !node.key?('connected'), 'native-only response')

request = reset_fixture.merge('id'=>'default')
check(OCMultiport.delay(request)['node'] == '新加坡 / A', 'default GLOBAL chain')
$fixture[:mode] = 'direct'
check(OCMultiport.delay(request)['node'] == 'DIRECT', 'direct mode')
$fixture[:mode] = 'rule'
result = OCMultiport.delay(request)
check(result['delay'].nil? && result['note'].include?('规则模式'), 'no fake GLOBAL delay')

request = reset_fixture
$fixture[:node_failure] = true
check(OCMultiport.delay(request)['delay'].nil?, 'native timeout')
check($fixture[:curl_calls].empty?, 'timeout does not launch entry check')
request = reset_fixture
$fixture[:saved]['entries'][0]['enabled'] = false
check(OCMultiport.delay(request)['delay'].nil?, 'disabled entry')
check($fixture[:api_calls].empty?, 'disabled entry performs no API requests')
request = reset_fixture
$fixture[:not_listening] = true
check(OCMultiport.delay(request)['delay'].nil? && $fixture[:api_calls].empty?, 'unapplied entry')
request = reset_fixture
$fixture[:switch_node] = true
conflict { OCMultiport.delay(request) }
request = reset_fixture
$fixture[:change_config] = true
conflict { OCMultiport.delay(request) }
request = reset_fixture
conflict { OCMultiport.delay(request.merge('revision'=>6)) }
check(!OCMultiport.respond_to?(:entry_check) && !OCMultiport.respond_to?(:probe), 'entry probe removed')
puts 'PASS: native-only delay, encoded panel parameters, default modes, disabled entries and stale revision/selection'
