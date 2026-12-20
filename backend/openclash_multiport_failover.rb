# Loaded by openclash_proxy_multiport.rb. Only this process owns runtime counters.
module OCMultiport
  SELECT_PREFIX = 'oc-mp-failover-'
  REPORT = '/tmp/oc-multiport-status.json'
  DEFAULTS = {'interval'=>30, 'timeout'=>5000, 'failures'=>3, 'recoveries'=>3, 'idle'=>60, 'sample'=>5}.freeze
  LIMITS = {'interval'=>1..3600, 'timeout'=>100..30000, 'failures'=>1..30, 'recoveries'=>1..30,
            'idle'=>1..86400, 'sample'=>1..300}.freeze
  module_function

  def with_lock(blocking=false, path='/var/lock/oc-multiport.lock')
    Dir.mkdir('/var/lock', 0755) unless File.directory?('/var/lock')
    File.open(path, File::RDWR|File::CREAT, 0600) do |lock|
      raise Conflict, '其他操作正在应用，请稍后重试' unless lock.flock(blocking ? File::LOCK_EX : File::LOCK_EX|File::LOCK_NB)
      yield
    end
  end

  def outlet(e)
    e['failover'] ? SELECT_PREFIX + e['id'] : e['node']
  end

  def candidates(e, groups)
    [e['node']] + groups.find { |g| g['id'] == e['failover'] }.fetch('nodes')
  end

  # Only concrete proxies can be named both in select.proxies and /proxies/:name.
  def concrete(config)
    Array(config['proxies']).filter_map do |p|
      next unless p.is_a?(Hash) && !%w[direct pass passrule reject rejectdrop dns compatible].include?(p['type'].to_s.downcase.delete('-_'))
      p['name']
    end
  end

  def validate_failover(data, entries, config=nil, live=nil, old={})
    settings = data.fetch('settings', DEFAULTS)
    unless settings.is_a?(Hash) && settings.keys.sort == DEFAULTS.keys.sort &&
           LIMITS.all? { |k, range| settings[k].is_a?(Integer) && range.cover?(settings[k]) }
      raise Failure, '健康检查参数不完整或超出范围'
    end
    groups = data.fetch('groups', [])
    raise Failure, '备用组必须是列表，最多 100 组' unless groups.is_a?(Array) && groups.size <= 100
    # Preserve unchanged names lost in a subscription update so users can
    # repair one group or port at a time. New references must always resolve.
    names, ids, nodes, required = [], [], [], []
    groups = groups.map do |g|
      raise Failure, '备用组格式错误' unless g.is_a?(Hash)
      id, name, list = g.values_at('id', 'name', 'nodes')
      raise Failure, '备用组标识重复或无效' unless id.is_a?(String) && id.match?(/\Afg_[a-zA-Z0-9_]{1,80}\z/) && !ids.include?(id)
      raise Failure, '请填写有效的备用组名称' unless name.is_a?(String) && name.size.between?(1,64) && !name.match?(/[\x00-\x1f\x7f]/) && !name.strip.empty?
      raise Failure, '备用组名称重复' if names.include?(name.strip.downcase)
      raise Failure, '每组请选择 1 至 100 个不重复的备用节点' unless list.is_a?(Array) && list.size.between?(1,100) && list.uniq == list
      names << name.strip.downcase
      ids << id
      previous = old.fetch('groups', []).find { |item| item['id'] == id }
      required.concat(list - (previous ? previous['nodes'] : []))
      nodes.concat(list)
      {'id'=>id, 'name'=>name.strip, 'nodes'=>list}
    end
    entries.each do |e|
      next unless e.key?('failover')
      raise Failure, "端口 #{e['port']} 引用的备用组不存在，请先解除绑定" unless ids.include?(e['failover'])
      raise Failure, "端口 #{e['port']} 的主节点不能同时作为备用节点" if candidates(e, groups).drop(1).include?(e['node'])
      previous = old.fetch('entries', []).find { |item| item['id'] == e['id'] }
      if !previous || previous['failover'] != e['failover'] || (!previous['enabled'] && e['enabled'])
        required.concat(candidates(e, groups))
      elsif previous['node'] != e['node']
        required << e['node']
      end
      nodes << e['node']
    end
    allowed = concrete(config).to_h { |name| [name,true] } if config
    required = required.to_h { |name| [name,true] }
    nodes.uniq.each do |name|
      unless name.is_a?(String) && name.bytesize.between?(1,1024) && !name.strip.empty? && !name.match?(/[\x00-\x1f\x7f]/) &&
             !%w[DIRECT GLOBAL REJECT REJECT-DROP PASS PASS-RULE COMPATIBLE].include?(name.upcase)
        raise Failure, '故障转移只能使用有效的代理节点'
      end
      if config && (required[name] || allowed[name]) && (!allowed[name] || !live[name].is_a?(Hash) || live[name]['all'])
        raise Failure, "请改选当前配置已加载的独立节点：#{name}"
      end
    end
    [groups, settings]
  end

  def reconcile_selectors(config, entries, groups)
    original = config.fetch('proxy-groups', [])
    raise Failure, '策略组格式错误' unless original.is_a?(Array)
    kept = original.reject do |g|
      g.is_a?(Hash) && g['x-oc-mp-id'].to_s.match?(/\Amp_\w+\z/) && g['name'] == SELECT_PREFIX + g['x-oc-mp-id']
    end
    generated = original - kept
    entries.each do |e|
      if !e['failover'] && generated.any? { |g| e['node'] == g['name'] }
        raise Failure, '请通过故障转移组绑定入口，不能直接使用其他端口的独立策略组'
      end
    end
    allowed = concrete(config)
    omitted = []
    entries.each do |e|
      next unless e['enabled'] && e['failover']
      name = outlet(e)
      if kept.any? { |g| g['name'] == name } || allowed.include?(name) || config.fetch('proxy-providers', {}).key?(name)
        raise Failure, '独立故障转移组与原配置重名'
      end
      list = candidates(e, groups) & allowed
      if list.empty?
        # Subscription removed every candidate. Never let the listener use the default route.
        omitted << e['id']
        next
      end
      kept << {'name'=>name, 'type'=>'select', 'proxies'=>list, 'hidden'=>true, 'x-oc-mp-id'=>e['id']}
    end
    config['proxy-groups'] = kept unless original == kept
    omitted
  end

  # Shared health, independent listener histories. All times are monotonic.
  class Monitor
    def initialize(data)
      @settings = data.fetch('settings', DEFAULTS)
      @ports = {}
      data['entries'].each do |e|
        next unless e['enabled'] && e['failover']
        @ports[e['id']] = {list: OCMultiport.candidates(e, data['groups'])}
      end
      @health = {}
      @ports.each_value { |p| p[:list].each { |n| @health[n] = {good: 0, bad: 0} } }
    end

    def sync(config, live)
      allowed = OCMultiport.concrete(config)
      @ports.each do |id, p|
        name = SELECT_PREFIX + id
        group = live[name]
        list = p[:list] & allowed
        unless list.empty?
          valid = Array(config['proxy-groups']).any? { |g| g['name'] == name && g['x-oc-mp-id'] == id } &&
                  Array(config['listeners']).any? { |l| l['name'] == PREFIX + id && l['proxy'] == name } &&
                  group && group['all'] == list && list.include?(group['now'])
          raise Conflict, '等待内核同步' unless valid
        end
        current = list.empty? ? nil : group['now']
        reset(p) if current != p[:current]
        p[:current] = current
        p[:available] = list
      end
      @health.keys & allowed
    end

    def observe(results)
      results.each do |name, ok|
        h = @health.fetch(name)
        h[:bad] = ok == false ? h[:bad] + 1 : 0
        h[:good] = ok ? h[:good] + 1 : 0
        h[:down] = true if h[:bad] >= @settings['failures']
        h[:down] = false if h[:good] >= @settings['recoveries']
      end
      @ports.each_value { |p| reset(p) unless recovered?(p) }
    end

    def usable?(name)
      h = @health.fetch(name)
      !h[:down] && h[:good] > 0
    end

    def recovered?(p)
      main = p[:list].first
      p[:current] && p[:current] != main && p[:available].include?(main) &&
        @health[main][:good] >= @settings['recoveries']
    end

    def waiting?
      @ports.values.any? { |p| recovered?(p) }
    end

    def reset(p)
      p[:last] = p[:since] = p[:baseline] = nil
      p[:idle] = 0
    end

    def sample(now, snapshot)
      counters = {}
      rows = snapshot.fetch('connections')
      # Mihomo serializes a nil slice as null when there are no connections.
      rows = [] if rows.nil? && snapshot['uploadTotal'].is_a?(Integer) && snapshot['downloadTotal'].is_a?(Integer)
      raise Failure unless rows.is_a?(Array)
      rows.each do |c|
        inbound = c.fetch('metadata').fetch('inboundName')
        raise Failure unless inbound.is_a?(String)
        next unless inbound.start_with?(PREFIX) && @ports.key?(inbound.delete_prefix(PREFIX))
        bytes = c.values_at('upload', 'download')
        raise Failure unless c['id'].is_a?(String) && !c['id'].empty? && bytes.all? { |b| b.is_a?(Integer) && b >= 0 }
        (counters[inbound] ||= {})[c['id']] = bytes
      end
      @ports.each do |id, p|
        next unless recovered?(p)
        values = counters[PREFIX + id] || {}
        if !p[:last] || now - p[:last] > @settings['sample'] * 1.5 + 1 ||
           values.any? { |key, bytes| p[:baseline][key] != bytes }
          p[:since] = now
        end
        p[:last], p[:baseline] = now, values
        p[:idle] = (now - p[:since]).floor
      end
    rescue StandardError
      @ports.each_value { |p| reset(p) }
    end

    def due?(p)
      recovered?(p) && p[:idle] >= @settings['idle']
    end

    def confirmations
      @ports.values.select { |p| due?(p) }.map { |p| p[:list].first }.uniq
    end

    def decide(confirmed)
      @ports.each do |id, p|
        current = p[:current]
        next unless current
        main = p[:list].first
        target = if @health[current][:down]
                   p[:available].find { |n| usable?(n) }
                 elsif due?(p) && confirmed.include?(main)
                   main
                 end
        next unless target && target != current
        yield SELECT_PREFIX + id, current, target, p[:available]
        p[:current] = target
        reset(p)
      end
    end

    def report
      ports = {}
      @ports.each do |id, p|
        current = p[:current]
        phase = if p[:available].all? { |n| @health[n][:down] }
                  'fault'
                elsif current == p[:list].first
                  'primary'
                elsif recovered?(p)
                  'waiting'
                else
                  'backup'
                end
        ports[id] = {'current'=>current, 'phase'=>phase, 'idle'=>p[:idle] || 0}
      end
      health = @health.transform_values { |h| h[:down] ? 'down' : h[:good] > 0 ? 'up' : 'unknown' }
      (@health.keys - @ports.values.flat_map { |p| p[:available] }).each { |n| health[n] = 'missing' }
      {'ports'=>ports, 'health'=>health}
    end
  end

  def health_probe(config, name, timeout)
    path = '/proxies/' + url_component(name) + '/delay?url=' + url_component(DELAY_URL) + '&timeout=' + timeout.to_s
    value = api(config, 'GET', path, nil, timeout / 1000.0 + 3)['delay']
    value.is_a?(Integer) && value.between?(1,65535) ? true : nil
  rescue ProbeFailure
    false
  rescue StandardError
    nil # Transport, authentication or malformed API response. Never count as failure.
  end

  def generation(path)
    [STORE, path].map do |file|
      stat = File.stat(file)
      [file, stat.ino, stat.mtime, stat.size]
    end
  end

  def select_proxy(config, stamp, name, current, target, list)
    with_lock do
      raise Conflict unless generation(runtime_path) == stamp
      endpoint = '/proxies/' + url_component(name)
      group = api(config, 'GET', endpoint, nil, 3)
      raise Conflict unless group['now'] == current && group['all'] == list && list.include?(target)
      api(config, 'PUT', endpoint, {'name'=>target}, 3)
      raise Conflict unless api(config, 'GET', endpoint, nil, 3)['now'] == target
    end
  end

  def clock
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # The worker pool is separate from the sampling loop. A slow /delay must not
  # block /connections or hold the configuration lock.
  def watch(data, path, stamp)
    config = read_yaml(path)
    settings = data.fetch('settings', DEFAULTS)
    monitor = Monitor.new(data)
    next_round = next_sample = next_sync = 0
    names = []
    pool = []
    results = Queue.new
    pending = 0
    loop do
      now = clock
      if now >= next_sync || !results.empty? || now >= next_sample || (pending.zero? && now >= next_round)
        raise Conflict unless generation(path) == stamp
        if now >= next_sync
          raise Conflict unless runtime_path == path
          live = api(config, 'GET', '/proxies', nil, 4).fetch('proxies')
          names = monitor.sync(config, live)
          next_sync = now + 5
        end
        confirmed = []
        samples = {}
        until results.empty?
          name, ok, confirm = results.pop
          pending -= 1
          samples[name] = ok
          confirmed << name if confirm && ok
        end
        monitor.observe(samples) unless samples.empty?
        if now >= next_sample || !confirmed.empty?
          if monitor.waiting?
            snapshot = begin
              api(config, 'GET', '/connections', nil, 4)
            rescue StandardError
              nil
            end
            monitor.sample(clock, snapshot)
          end
          next_sample = now + settings['sample']
        end
        monitor.decide(confirmed) do |group, current, target, list|
          select_proxy(config, stamp, group, current, target, list)
        end
        raise Conflict unless generation(path) == stamp
        atomic(REPORT, encode(monitor.report.merge('ok'=>true, 'revision'=>data['revision'])))
        if pending.zero?
          checks = monitor.confirmations
          batch = checks
          if now >= next_round
            batch = checks | names
            next_round = now + settings['interval']
          end
          unless batch.empty?
            pool.each(&:join)
            pending = batch.size
            jobs = Queue.new
            batch.each { |n| jobs << n }
            jobs.close
            pool = Array.new([pending, 5].min) do
              Thread.new do
                while (node = jobs.pop)
                  results << [node, health_probe(config, node, settings['timeout']), checks.include?(node)]
                end
              end
            end
          end
        end
      end
      sleep 0.25
    end
  ensure
    pool&.each(&:kill)
    pool&.each(&:join)
  end

  def supervise
    inactive = nil
    with_lock(false, '/var/lock/oc-multiport-watch.lock') do
      loop do
        begin
          File.unlink(REPORT) if File.file?(REPORT)
          # An unused service only stats the store once per wake-up.
          current = File.file?(STORE) && File.stat(STORE)
          key = current && [current.ino, current.mtime, current.size]
          if key != inactive && current
            data = saved
          else
            data = nil
          end
          if data && data['entries'].any? { |e| e['enabled'] && e['failover'] }
            path = runtime_path
            stamp = generation(path)
            raise Conflict unless saved == data
            watch(data, path, stamp)
          else
            inactive = key
          end
        rescue StandardError
          # On reload or controller loss discard in-flight checks and idle windows.
          File.unlink(REPORT) if File.file?(REPORT)
        end
        sleep 5
      end
    end
  end
end
