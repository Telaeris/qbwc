class QBWC::Job

  attr_reader :name, :company, :worker_class

  def initialize(name, enabled, company, worker_class, requests = [], data = nil)
    @name = name
    @enabled = enabled
    @company = company || QBWC.company_file_path
    @worker_class = worker_class
    @data = data
    unless name&.match(/check_for_|query_/).present?
      QBWC.logger_info("JOB CREATED - Name: '#{name}' | Company: '#{@company}' | Worker: #{worker_class} | Enabled: #{enabled}", context: 'JOB')
    end

    default_key = [nil, company]
    requests = [requests].compact unless Hash === requests || Array === requests
    requests = { default_key => requests } unless Hash === requests || requests.empty?
    @requests = requests

    @request_index = { default_key => 0 }
  end

  def worker
    worker_class.constantize.new
  end

  def process_response(qbxml_response, response, session, advance)
    QBWC.logger_info("Job '#{name}' - PROCESSING QUICKBOOKS RESPONSE | Advance to next: #{advance}", context: 'JOB')
    QBWC.logger_info("Job '#{name}' - Response content: #{qbxml_response}", context: 'JOB', level: :debug) if QBWC.log_requests_and_responses
    request_list = requests(session)
    completed_request = request_list[request_index(session)] if request_list
    advance_next_request(session) if advance
    QBWC.logger_info("Job '#{name}' - Delegating to worker.handle_response", context: 'JOB')
    worker.handle_response(response, session, self, completed_request, data)
  end

  def advance_next_request(session)
    new_index = request_index(session) + 1
    QBWC.logger_info("Job '#{name}' - Advancing request index: #{request_index(session)} -> #{new_index}", context: 'JOB')
    @request_index[session.key] = new_index
  end

  def enable
    self.enabled = true
  end

  def disable
    self.enabled = false
  end

  def pending?(session)
    if !enabled?
      QBWC.logger_info("Job '#{name}' - SKIPPED (not enabled)", context: 'JOB')
      return false
    end
    sr = worker.should_run?(self, session, @data)
    unless name&.match(/check_for_|query_/).present?
      QBWC.logger_info("Job '#{name}' - Worker.should_run? returned: #{sr ? 'YES' : 'NO'}", context: 'JOB')
    end
    return sr
  end

  def enabled?
    @enabled
  end

  def requests(session)
    secondary_key = session.key.dup
    secondary_key[0] = nil # username = nil
    result = nil
    [session.key, secondary_key].each do |k|
      result ||= (@requests || {})[k]
    end
    result
  end

  def set_requests(session, requests)
    @requests ||= {}
    @requests[session.key] = requests
  end

  def requests=(requests)
    @requests = requests
  end

  def data
    @data
  end

  def data=(d)
    @data = d
  end

  def request_index(session)
    @request_index[session.key] || 0
  end

  def requests_provided_when_job_added
    @requests_provided_when_job_added
  end

  def requests_provided_when_job_added=(value)
    @requests_provided_when_job_added = value
  end

  def next_request(session = QBWC::Session.get)
    reqs = requests session

    # Generate and save the requests to run when starting the job.
    if (reqs.nil? || reqs.empty?) && ! self.requests_provided_when_job_added
      QBWC.logger_info("Job '#{name}' - Generating QBXML requests from worker", context: 'JOB')
      greqs = worker.requests(self, session, @data)
      greqs = [greqs] unless greqs.nil? || greqs.is_a?(Array)
      set_requests session, greqs
      reqs = requests session
    end

    QBWC.logger_info("Job '#{name}' - Total requests available: #{reqs.try(:length) || 0}", context: 'JOB', level: :debug) if QBWC.log_requests_and_responses
    ri = request_index session
    QBWC.logger_info("Job '#{name}' - Current request index: #{ri}", context: 'JOB')
    if ri.nil? || reqs.nil? || ri >= reqs.length
      QBWC.logger_info("Job '#{name}' - NO MORE REQUESTS (all completed)", context: 'JOB')
      return nil
    end
    nr = reqs[ri]
    QBWC.logger_info("Job '#{name}' - Next request content: #{nr}", context: 'JOB', level: :debug) if QBWC.log_requests_and_responses
    return QBWC::Request.new(nr) if nr
  end
  alias :next :next_request  # Deprecated method name 'next'

  def reset
    QBWC.logger_info("Job '#{name}' - RESET (clearing request index and requests)", context: 'JOB')
    @request_index = {}
    @requests = {} unless self.requests_provided_when_job_added
  end

end
