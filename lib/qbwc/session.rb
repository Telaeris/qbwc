class QBWC::Session

  attr_reader :user, :company, :ticket, :progress
  attr_accessor :error, :status_code, :status_severity

  @@session = nil

	def self.get(ticket = nil)
		@@session
	end

  def initialize(user = nil, company = nil, ticket = nil)
    @user = user
    @company = company
    @current_job = nil
    @error = nil
    @progress = 0
    @iterator_id = nil
    @initial_job_count = pending_jobs.length

    @ticket = ticket || Digest::SHA1.hexdigest("#{Rails.application.config.try(:secret_key_base) || Rails.application.config.try(:secret_token)}#{SecureRandom.uuid}")

    @@session = self
    QBWC.log("NEW SESSION INITIALIZED", context: 'SESSION')
    QBWC.log("User: #{user} | Company: #{company} | Ticket: #{@ticket}", context: 'SESSION')
    QBWC.log("Initial pending job count: #{@initial_job_count}", context: 'SESSION')
    reset(ticket.nil?)
  end

  def key
    [user, company]
  end

  def response_is_error?
    self.error && self.status_severity == 'Error'
  end

  def error_and_stop_requested?
    response_is_error? && QBWC::on_error == 'stopOnError'
  end

  def finished?
    self.progress == 100
  end

  def next_request
    QBWC.log("Fetching next request - Current Job: #{current_job.try(:name) || 'none'}", context: 'SESSION')
    if current_job.nil? || error_and_stop_requested?
      self.progress = 100
      QBWC.log("No current job or error with stopOnError requested - Setting progress to 100%", context: 'SESSION')
      complete_with_success unless response_is_error?
      return nil
    end
    until (request = current_job.next_request(self)) do
      QBWC.log("Job '#{current_job.try(:name)}' completed all requests - Moving to next pending job", context: 'SESSION')
      pending_jobs.shift
      reset(true) or break
    end
    jobs_completed = @initial_job_count - pending_jobs.length
    self.progress = ((jobs_completed.to_f  / @initial_job_count.to_f ) * 100).to_i
    QBWC.log("Sync Progress: #{self.progress}% | Jobs Completed: #{jobs_completed}/#{@initial_job_count}", context: 'SESSION')
    complete_with_success if finished?
    request
  end
  alias :next :next_request  # Deprecated method name 'next'

  def current_request
    QBWC.log("Getting current request to send to QuickBooks", context: 'SESSION')
    request = self.next_request
    if request && self.iterator_id.present?
      QBWC.log("Iterator query in progress - Iterator ID: #{self.iterator_id} - Continuing paginated request", context: 'SESSION')
      request = request.to_hash
      requestID = request.values.first["xml_attributes"]["requestID"]
      request.delete('xml_attributes')
      request.values.first['xml_attributes'] = {'iterator' => 'Continue', 'iteratorID' => self.iterator_id, 'requestID' => requestID}
      request = QBWC::Request.new(request)
    end
    QBWC.log("Current request status: #{request ? 'READY TO SEND' : 'NO REQUEST AVAILABLE'}", context: 'SESSION')
    request
  end

  def request_to_send
    current_job_name = current_job.try(:name) || 'none'
    QBWC.log("Preparing QBXML request from job '#{current_job_name}'", context: 'SESSION')
    request = current_request.try(:request) || ''
    QBWC.log("Request ready - Job: #{current_job_name} | Size: #{request.length} bytes", context: 'SESSION')
    QBWC.log("Request XML content: #{request}", context: 'SESSION', level: :debug) if QBWC.log_requests_and_responses

    request
  end

  def response=(qbxml_response)
    begin
      QBWC.log("PROCESSING QUICKBOOKS RESPONSE", context: 'SESSION')
      unless qbxml_response.nil?
        QBWC.log("Response received - Size: #{qbxml_response.to_s.length} bytes", context: 'SESSION')
        QBWC.log("Response XML content: #{qbxml_response}", context: 'SESSION', level: :debug) if QBWC.log_requests_and_responses
        response = QBWC.parser.from_qbxml(qbxml_response)["qbxml"]["qbxml_msgs_rs"].except("xml_attributes")
        response_type = response.keys.first
        response = response[response_type]
        QBWC.log("Response Type: #{response_type}", context: 'SESSION')
        parse_response_header(response)
      else
        QBWC.log("Response is nil - Skipping XML parsing", context: 'SESSION')
      end
      QBWC.log("Delegating response processing to job: #{self.current_job.try(:name) || 'none'}", context: 'SESSION')
      self.current_job.process_response(qbxml_response, response, self, iterator_id.blank?) unless self.current_job.nil?
      QBWC.log("Response processed - Advancing to next request", context: 'SESSION')
      self.next_request # search next request

    rescue => e
      self.error = e.message
      QBWC.log("EXCEPTION DURING RESPONSE PROCESSING", context: 'SESSION', level: :error)
      QBWC.log("Error Message: #{e.message}", context: 'SESSION', level: :error)
      QBWC.log("Error Class: #{e.class}", context: 'SESSION', level: :error)
      QBWC.log("Backtrace: #{e.backtrace.first(5).join(' -> ')}", context: 'SESSION', level: :error)
    end
  end

  def save
  end

  def began_at
    @session.created_at
  end

  def destroy
    QBWC.log("DESTROYING SESSION - Ticket: #{@ticket}", context: 'SESSION')
    self.freeze
    @@session = nil
  end

  protected

  attr_accessor :current_job, :iterator_id
  attr_writer :progress

  private

  def reset(reset_job = false)
    self.current_job = pending_jobs.first
    QBWC.log("Session reset - Current job: #{self.current_job.try(:name) || 'none'} | Reset job state: #{reset_job}", context: 'SESSION')
    self.current_job.reset if reset_job && self.current_job
    return self.current_job
  end

  def pending_jobs
    @pending_jobs ||= QBWC.pending_jobs(@company, self)
  end

  def complete_with_success
    QBWC.log("SESSION COMPLETED SUCCESSFULLY - All jobs finished without errors", context: 'SESSION')
    QBWC.log("Executing session_complete_success callback", context: 'SESSION') if QBWC.session_complete_success
    QBWC.session_complete_success.call(self) if QBWC.session_complete_success
  end

  def parse_response_header(response)
    QBWC.log("Parsing QuickBooks response headers", context: 'SESSION')

    self.iterator_id = nil
    self.error = nil
    self.status_code = nil
    self.status_severity = nil

    if response.is_a? Array
      response = response.find {|r| r.is_a?(Hash) && r['xml_attributes'] && r['xml_attributes']['statusCode'].to_i > 1} || response.first
    end
    return unless response.is_a?(Hash) && response['xml_attributes']

    @status_code, @status_severity, status_message, iterator_remaining_count, iterator_id = \
      response['xml_attributes'].values_at('statusCode', 'statusSeverity', 'statusMessage', 
                                               'iteratorRemainingCount', 'iteratorID')
    QBWC.log("Response Header - Status Code: #{@status_code} | Severity: #{@status_severity} | Message: #{status_message}", context: 'SESSION')

    if @status_severity == 'Error' || @status_severity == 'Warn'
      self.error = "QBWC #{@status_severity.upcase}: #{@status_code} - #{status_message}"
      log_level = @status_severity == 'Error' ? :error : :warn
      QBWC.log("QuickBooks returned #{@status_severity.upcase}: #{self.error}", context: 'SESSION', level: log_level)
    end

    if iterator_remaining_count.to_i > 0 && @status_severity != 'Error'
      self.iterator_id = iterator_id
      QBWC.log("Iterator query detected - Iterator ID: #{iterator_id} | Remaining records: #{iterator_remaining_count}", context: 'SESSION')
    end

  end
end
