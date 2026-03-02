class QBWC::ActiveRecord::Session < QBWC::Session
  class QbwcSession < ActiveRecord::Base
    attr_accessible :company, :ticket, :user unless Rails::VERSION::MAJOR >= 4
  end

	def self.get(ticket)
		QBWC.logger_info("Looking up session in database - Ticket: #{ticket}", context: 'AR_SESSION(Processing in CRM)')
		session = QbwcSession.find_by_ticket(ticket)
		if session
			QBWC.logger_info("Session found in database - User: #{session.user} | Company: #{session.company}", context: 'AR_SESSION(Processing in CRM)')
			self.new(session)
		else
			QBWC.logger_info("Session NOT found in database for ticket: #{ticket}", context: 'AR_SESSION(Processing in CRM)', level: :warn)
			nil
		end
	end

  def initialize(session_or_user = nil, company = nil, ticket = nil)
    if session_or_user.is_a? QbwcSession
      QBWC.logger_info("RESTORING SESSION FROM DATABASE - Ticket: #{session_or_user.ticket}", context: 'AR_SESSION(Processing in CRM)')
      @session = session_or_user
      # Restore current job from saved one on QbwcSession
      @current_job = QBWC.get_job(@session.current_job) if @session.current_job
      # Restore pending jobs from saved list on QbwcSession
      @pending_jobs = @session.pending_jobs.split(',').map { |job_name| QBWC.get_job(job_name) }.select { |job| ! job.nil? }
      QBWC.logger_info("Session restored - Current job: #{@session.current_job} | Pending jobs: #{@session.pending_jobs}", context: 'AR_SESSION(Processing in CRM)')
      super(@session.user, @session.company, @session.ticket)
    else
      QBWC.logger_info("CREATING NEW AR SESSION - User: #{session_or_user} | Company: #{company}", context: 'AR_SESSION(Processing in CRM)')
      super
      @session = QbwcSession.new
      @session.user = self.user
      @session.company = self.company
      @session.ticket = self.ticket
      self.save
      QBWC.logger_info("New AR session created and persisted - Ticket: #{self.ticket}", context: 'AR_SESSION(Processing in CRM)')
      @session
    end
  end

  def save
    QBWC.logger_info("SAVING SESSION TO DATABASE - Progress: #{progress}% | Error: #{error || 'none'}", context: 'AR_SESSION(Processing in CRM)')
    @session.pending_jobs = pending_jobs.map(&:name).join(',')
    @session.current_job = current_job.try(:name)
    @session.save
    QBWC.logger_info("Session saved - Current job: #{@session.current_job} | Pending: #{@session.pending_jobs}", context: 'AR_SESSION(Processing in CRM)')
    super
  end

  def destroy
    QBWC.logger_info("DESTROYING AR SESSION FROM DATABASE - Ticket: #{@session.ticket}", context: 'AR_SESSION(Processing in CRM)')
    @session.destroy
    super
  end

  [:error, :progress, :iterator_id].each do |method|
    define_method method do
      @session.send(method)
    end
    define_method "#{method}=" do |value|
      @session.send("#{method}=", value)
    end
  end
  protected :progress=, :iterator_id=, :iterator_id

end
