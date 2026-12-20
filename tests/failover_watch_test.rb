# Exercise real worker threads, timer loop and GET/PUT confirmation with an in-memory core.
require_relative '../backend/openclash_proxy_multiport'
module OCMultiport
  class Done < StandardError; end
  class << self
    def generation(*); 1; end
    def runtime_path; 'mock'; end
    def read_yaml(*); $config; end
    def with_lock; yield; end
    def api(_, method, path, body=nil, *)
      case path
      when '/connections'
        return {'connections'=>nil, 'uploadTotal'=>0, 'downloadTotal'=>0}
      when '/proxies'
        return {'proxies'=>$live}
      when /delay\?/
        raise unless path.end_with?('&timeout=5000')
        name = path.split('/')[2]
        $mutex.synchronize do
          $active += 1
          $peak = [$peak,$active].max
          $counts[name] += 1
        end
        sleep 0.04
        $mutex.synchronize { $active -= 1 }
        raise ProbeFailure if name == 'A' && $counts[name] <= 2
        return {'delay'=>20}
      else
        group = $live.fetch(path.split('/').last)
        if method == 'PUT'
          $switches << body['name']
          group['now'] = body['name']
        end
        group
      end
    end
    def atomic(path, content)
      raise unless path == REPORT
      snap = decode(content)
      raise Done if $switches.size == 4 && snap['ports'].values.all? { |p| p['phase'] == 'primary' }
    end
  end
end

mp = OCMultiport
names = %w[A B C D E F G]
entries = %w[mp_one mp_two].map { |id| {'id'=>id, 'enabled'=>true, 'node'=>'A','failover'=>'fg_1'} }
groups = [{'id'=>'fg_1','nodes'=>names.drop(1)}]
$config = mp.merge({'proxies'=>names.map { |name| {'name'=>name,'type'=>'ss'} }},entries,groups)
$live = entries.to_h { |e| [mp.outlet(e), {'now'=>'A','all'=>names}] }
$active = $peak = 0
$mutex = Mutex.new
$counts = Hash.new(0)
$switches = []
settings = mp::DEFAULTS.merge('interval'=>1,'failures'=>2,'recoveries'=>2,'sample'=>1,'idle'=>1)
worker = Thread.new do
  mp.watch({'revision'=>1,'entries'=>entries,'groups'=>groups,'settings'=>settings}, 'mock', 1)
rescue OCMultiport::Done
end
raise "watch timed out #{$counts} #{$switches}" unless worker.join(10)
raise unless $peak == 5 && $switches == %w[B B A A] && $counts['A'].between?(5,7)
puts 'PASS: watch, deduplicated probes, five workers, real timers, confirmed emergency and idle selections'
