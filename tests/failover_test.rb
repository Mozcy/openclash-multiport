require_relative '../backend/openclash_proxy_multiport'
MP = OCMultiport
def check(value)
  raise "failed at #{caller.first}" unless value
end
def rejects
  yield
  raise "expected rejection at #{caller.first}"
rescue MP::Failure
end

old = {'id'=>'mp_a', 'port'=>17893, 'node'=>'A', 'username'=>'test', 'password'=>'fixture',
       'host'=>'192.0.2.1', 'enabled'=>true}
legacy = MP.validate([old])
defaults = {'interval'=>10, 'timeout'=>2000, 'failures'=>2, 'recoveries'=>1, 'idle'=>5, 'sample'=>5}
check(MP.validate_failover({}, legacy) == [[], defaults])
saved = {'interval'=>30, 'timeout'=>5000, 'failures'=>3, 'recoveries'=>3, 'idle'=>60, 'sample'=>5}
check(MP.validate_failover({'settings'=>saved}, legacy) == [[], saved])
check(MP.listeners(legacy).first['proxy'] == 'A')
entries = MP.validate([old.merge('failover'=>'fg_1'), old.merge('id'=>'mp_b','port'=>17894,'failover'=>'fg_1')])
groups = [{'id'=>'fg_1','name'=>'Shared','nodes'=>%w[B C]}]
data = {'entries'=>entries,'groups'=>groups,'revision'=>7,'settings'=>saved}
config = {'proxies'=>%w[A B C].map { |n| {'name'=>n,'type'=>'ss'} },
          'proxy-groups'=>[{'name'=>'User','type'=>'select','proxies'=>['A']}], 'mixed-port'=>7893}
live = %w[A B C].to_h { |n| [n,{'type'=>'Shadowsocks'}] }
MP.validate_failover(data, entries, config, live)
[[], groups*2, [groups.first.merge('nodes'=>[])], [groups.first.merge('nodes'=>%w[B B])],
 [groups.first.merge('nodes'=>['A'])], [groups.first.merge('nodes'=>['GLOBAL'])]].each do |bad|
  rejects { MP.validate_failover(data.merge('groups'=>bad),entries,config,live) }
end
rejects { MP.validate_failover(data.merge('settings'=>MP::DEFAULTS.merge('timeout'=>40000)),entries) }
generated = MP.merge(config, entries, groups)
check(generated == MP.merge(generated,entries,groups))
check(MP.merge(generated,legacy)['proxy-groups'] == config['proxy-groups'])
check(generated['listeners'].first['users'] == MP.listeners(legacy).first['users'])
a,b = entries.map { |e| MP.outlet(e) }
check(a != b && generated['listeners'].map { |l| l['proxy'] } == [a,b])
rejects { MP.merge(config.merge('proxy-groups'=>[{'name'=>a}]), entries,groups) }
partial = MP.merge(config.merge('proxies'=>config['proxies'].drop(1)),entries,groups)
check(partial['proxy-groups'].last['proxies'] == %w[B C])
missing = MP.merge(config.merge('proxies'=>[]),entries,groups)
check(missing['listeners'].empty?)
MP.validate_failover(data, entries, missing, {}, data)
MP.validate_failover(data, entries, partial, live, data)
rejects { MP.validate_failover(data, entries, partial, live) }
rejects { MP.validate_failover(data, entries, missing, {}, data.merge('entries'=>[])) }
m = MP::Monitor.new(data)
m.sync(missing, {})
check(m.report['ports']['mp_a']['phase'] == 'fault')
[a,b].each { |name| live[name] = {'now'=>'A','all'=>%w[A B C]} }
check(m.sync(generated,live).sort == %w[A B C])
def choose(m,live,confirmed=[])
  m.decide(confirmed) do |name, current, selected, list|
    check(name.start_with?(MP::SELECT_PREFIX) && list.include?(selected) && current == live[name]['now'])
    live[name]['now'] = selected
  end
end
# Without persisted settings, fail over on the second failure and wait for an idle sample after recovery.
fresh = MP::Monitor.new(data.reject { |key, _| key == 'settings' })
fresh.sync(generated, live)
fresh.observe('A'=>false, 'B'=>true)
choose(fresh, live)
check(live[a]['now'] == 'A')
fresh.observe('A'=>false, 'B'=>true)
choose(fresh, live)
check(live[a]['now'] == 'B')
fresh.observe('A'=>true)
check(fresh.waiting?)
fresh.sample(0, {'connections'=>[]})
check(fresh.confirmations.empty?)
fresh.sample(5, {'connections'=>[]})
check(fresh.confirmations == ['A'])
choose(fresh, live)
check(live[a]['now'] == 'B')
choose(fresh, live, ['A'])
check(live[a]['now'] == 'A' && live[b]['now'] == 'A')

# Previously saved thresholds and the longer idle window still apply.
3.times { m.observe('A'=>nil,'B'=>true,'C'=>true) }
2.times { m.observe('A'=>false) }
choose(m,live)
check(live[a]['now'] == 'A')
m.observe('A'=>false)
choose(m,live)
check(live[a]['now'] == 'B' && live[b]['now'] == 'B')
3.times { m.observe('B'=>false) }
choose(m,live)
check(live[a]['now'] == 'C')
3.times { m.observe('C'=>false) }
choose(m,live)
check(m.report['ports']['mp_a']['phase'] == 'fault')
3.times { m.observe('B'=>true) }
choose(m,live)
check(live[a]['now'] == 'B')
3.times { m.observe('A'=>true) }
check(m.waiting?)
def snapshot(traffic)
  {'connections'=>%w[mp_a mp_b mp_unrelated].map do |id|
    {'metadata'=>{'inboundName'=>MP::PREFIX + id}, 'id'=>id, 'upload'=>id == 'mp_a' ? 0 : traffic,
     'download'=>id == 'mp_b' ? traffic : 0}
  end}
end
(0..60).step(5) { |t| m.sample(t,snapshot(t)) }
check(m.confirmations == ['A'])
choose(m,live)
check(live[a]['now'] == 'B')
choose(m,live,['A'])
check(live[a]['now'] == 'A' && live[b]['now'] == 'B')
m.sample(65,snapshot(60))
check(m.report['ports']['mp_b']['idle'] == 5)
m.sample(70,nil)
check(m.report['ports']['mp_b']['idle'] == 0)
m.sample(75,snapshot(60))
m.sample(80,snapshot(60))
m.observe('A'=>false)
check(!m.waiting? && m.confirmations.empty?)
3.times { m.observe('A'=>true,'C'=>true) }
m.sample(85,snapshot(60))
m.sample(90,snapshot(60))
new_client = snapshot(60)
new_client['connections'][1]['id'] = 'another'
m.sample(95,new_client)
check(m.report['ports']['mp_b']['idle'] == 0)
m.sample(100,new_client)
new_client['connections'][1]['upload'] += 1
m.sample(105,new_client)
check(m.report['ports']['mp_b']['idle'] == 0)
m.sample(110,new_client)
new_client['connections'][1]['download'] += 1
m.sample(115,new_client)
check(m.report['ports']['mp_b']['idle'] == 0)
m.sample(120,new_client)
m.sample(125,{'connections'=>[{'metadata'=>{}}]})
check(m.report['ports']['mp_b']['idle'] == 0)
3.times { m.observe('B'=>false,'A'=>false) }
choose(m,live)
check(live[b]['now'] == 'C')
restarted = MP::Monitor.new(data)
restarted.sync(generated,live)
check(restarted.report['ports']['mp_b']['current'] == 'C' && !restarted.waiting?)
check(!MP.encode(restarted.report).include?('fixture'))

# Exercise real HTTP response classification and CAS guards with no network.
module OCMultiport
  class << self
    def capture(*args, **kw)
      raise if args.join.include?('fake-secret')
      [$http,'',Struct.new(:success?).new(true)]
    end
    def with_lock
      raise Conflict if $busy
      yield
    end
    def runtime_path; 'fixture'; end
    def generation(*); $generation; end
  end
end
api_config = {'external-controller'=>'127.0.0.1:9090','secret'=>'fake-secret'}
[503,504,401,500,404].each do |code|
  $http = "{}\n#{code}"
  check(MP.health_probe(api_config,'A',5000) == (code >= 503 ? false : nil))
end
$http = "{\"delay\":18}\n200"
check(MP.health_probe(api_config,'A',5000))
module OCMultiport
  class << self
    def api(_,method,endpoint,body=nil,*)
      raise unless endpoint == '/proxies/' + SELECT_PREFIX + 'mp_a'
      $writes << body if method == 'PUT'
      {'now'=>$writes.empty? || $ignored ? 'A' : 'B', 'all'=>%w[A B C]}
    end
  end
end
$writes = []
switch = proc { MP.select_proxy({}, 1, a, 'A', 'B', %w[A B C]) }
$generation = 2
rejects(&switch)
$generation = 1
$busy = true
rejects(&switch)
check($writes.empty?)
$busy = false
$ignored = true
rejects(&switch)
$ignored = false
$writes.clear
switch.call
check($writes == [{'name'=>'B'}])
puts 'PASS: validation, merge, per-port selection, recovery, idle sampling, outage, restart, lock and generation checks'
