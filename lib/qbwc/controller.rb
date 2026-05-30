require 'wash_out/version'
include WashOut

module QBWC
  module Controller

    AUTHENTICATE_NOT_VALID_USER = 'not a valid user (invalid username or password)'
    AUTHENTICATE_NO_WORK = 'none'

    def self.included(base)
      base.class_eval do
        soap_service
        skip_before_action :_authenticate_wsse, :_map_soap_parameters, :only => :qwc
        before_action :get_session, :except => [:qwc, :authenticate, :_generate_wsdl]
        after_action :save_session, :except => [:qwc, :authenticate, :_generate_wsdl, :close_connection, :connection_error]

        # wash_out changed the format of app/views/wash_with_soap/rpc/response.builder in commit
        # https://github.com/inossidabile/wash_out/commit/24a77f4a3d874562732c6e8c3a30e8defafea7cb
        wash_out_xml_namespace = (Gem::Version.new(WashOut::VERSION) < Gem::Version.new('0.9.1') ? 'tns:' : '')

        soap_action 'serverVersion', :to => :server_version,
                    :return => {'tns:serverVersionResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}serverVersionResponse"

        soap_action 'clientVersion', :to => :client_version,
                    :args   => {:strVersion => :string},
                    :return => {'tns:clientVersionResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}clientVersionResponse"

        soap_action 'authenticate',
                    :args   => {:strUserName => :string, :strPassword => :string},
                    :return => {'tns:authenticateResult' => StringArray},
                    :response_tag => "#{wash_out_xml_namespace}authenticateResponse"

        soap_action 'sendRequestXML', :to => :send_request,
                    :args   => {:ticket => :string, :strHCPResponse => :string, :strCompanyFilename => :string, :qbXMLCountry => :string, :qbXMLMajorVers => :string, :qbXMLMinorVers => :string},
                    :return => {'tns:sendRequestXMLResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}sendRequestXMLResponse"

        soap_action 'receiveResponseXML', :to => :receive_response,
                    :args   => {:ticket => :string, :response => :string, :hresult => :string, :message => :string},
                    :return => {'tns:receiveResponseXMLResult' => :integer},
                    :response_tag => "#{wash_out_xml_namespace}receiveResponseXMLResponse"

        soap_action 'closeConnection', :to => :close_connection,
                    :args   => {:ticket => :string},
                    :return => {'tns:closeConnectionResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}closeConnectionResponse"

        soap_action 'connectionError', :to => :connection_error,
                    :args   => {:ticket => :string, :hresult => :string, :message => :string},
                    :return => {'tns:connectionErrorResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}connectionErrorResponse"

        soap_action 'getLastError', :to => :get_last_error,
                    :args   => {:ticket => :string},
                    :return => {'tns:getLastErrorResult' => :string},
                    :response_tag => "#{wash_out_xml_namespace}getLastErrorResponse"
      end
    end

    def qwc
      # Optional tag
      scheduler_block = ''
      if !QBWC.minutes_to_run.nil?
        scheduler_block = <<SB
   <Scheduler>
      <RunEveryNMinutes>#{QBWC.minutes_to_run}</RunEveryNMinutes>
   </Scheduler>
SB
      end

      qwc = <<QWC
<QBWCXML>
   <AppName>#{app_name}</AppName>
   <AppID></AppID>
   <AppURL>#{qbwc_action_url(:only_path => false)}</AppURL>
   <AppDescription>Quickbooks integration</AppDescription>
   <AppSupport>#{QBWC.support_site_url || root_url(:protocol => 'https://')}</AppSupport>
   <UserName>#{QBWC.username}</UserName>
   <OwnerID>#{QBWC.owner_id}</OwnerID>
   <FileID>{#{file_id}}</FileID>
   <QBType>QBFS</QBType>
   <Style>Document</Style>
   #{scheduler_block}
</QBWCXML>
QWC
      send_data qwc, :filename => "#{Rails.application.class.try(:module_parent_name) || Rails.application.class.parent_name}.qwc", :content_type => 'application/x-qwc'
    end

    class StringArray < WashOut::Type
      map "tns:string" => [:string]
    end

    def server_version
      QBWC.log("ServerVersion request received from QuickBooks Web Connector", context: 'QB -> CRM')
      render :soap => {"tns:serverVersionResult" => server_version_response}
    end

    def client_version
      QBWC.log("ClientVersion request received - QBWC Client Version: #{params[:strVersion]}", context: 'VERSION')
      render :soap => {"tns:clientVersionResult" => check_client_version}
    end

    def authenticate
      QBWC.log("=" * 60, context: 'AUTH')
      QBWC.log("AUTHENTICATION REQUEST STARTED", context: 'AUTH')
      username = params[:strUserName]
      password = params[:strPassword]
      QBWC.log("Attempting to authenticate user: '#{username}'", context: 'AUTH')
      
      if !QBWC.authenticator.nil?
        QBWC.log("Using custom authenticator proc for authentication", context: 'AUTH')
        company_file_path = QBWC.authenticator.call(username, password)
      elsif username == QBWC.username && password == QBWC.password
        QBWC.log("Credentials matched configured QBWC username/password", context: 'AUTH')
        company_file_path = QBWC.company_file_path
      else
        QBWC.log("Credentials did not match configured values", context: 'AUTH', level: :warn)
        company_file_path = nil
      end

      ticket = nil
      if company_file_path.nil?
        QBWC.log("AUTHENTICATION FAILED - Invalid credentials for user '#{username}'", context: 'AUTH', level: :warn)
        company_file_path = AUTHENTICATE_NOT_VALID_USER
      else
        QBWC.log("Authentication successful - Creating session for company file: '#{company_file_path}'", context: 'AUTH')
        ticket = QBWC.storage_module::Session.new(username, company_file_path).ticket
        QBWC.log("New session created - Ticket: #{ticket}", context: 'AUTH')
        session = get_session(ticket)

        if !QBWC.pending_jobs(company_file_path, session).present?
          QBWC.log("No pending jobs found for company '#{company_file_path}' - Nothing to sync", context: 'AUTH')
          company_file_path = AUTHENTICATE_NO_WORK
        else
          QBWC.log("Pending jobs found - Ready to begin QuickBooks sync for '#{company_file_path}'", context: 'AUTH')
          QBWC.session_initializer.call(session) unless QBWC.session_initializer.nil?
        end
      end
      QBWC.log("AUTHENTICATION RESPONSE - Ticket: '#{ticket || 'empty'}', Result: '#{company_file_path}'", context: 'AUTH')
      QBWC.log("=" * 60, context: 'AUTH')
      render :soap => {"tns:authenticateResult" => {"tns:string" => [ticket || '', company_file_path]}}
    end

    def send_request
      QBWC.log("-" * 60, context: 'CRM -> QB')
      QBWC.log("SEND REQUEST TO QUICKBOOKS - BEGIN", context: 'CRM -> QB')
      QBWC.log("Session Ticket: #{params[:ticket]}", context: 'CRM -> QB')
      QBWC.log("QuickBooks Company File: #{params[:strCompanyFilename]}", context: 'CRM -> QB')
      QBWC.log("QuickBooks XML Version: #{params[:qbXMLMajorVers]}.#{params[:qbXMLMinorVers]}, Country: #{params[:qbXMLCountry]}", context: 'CRM -> QB')
      
      request = @session.request_to_send
      
      if request.present?
        QBWC.log("Sending QBXML request to QuickBooks Desktop - Request Size: #{request.to_s.length} bytes", context: 'CRM -> QB')
        QBWC.log("Request XML: #{request}", context: 'CRM -> QB', level: :debug) if QBWC.log_requests_and_responses
      else
        QBWC.log("No more requests to send - All jobs completed, returning empty response to QBWC", context: 'CRM -> QB')
      end
      QBWC.log("SEND REQUEST TO QUICKBOOKS - END", context: 'CRM -> QB')
      QBWC.log("-" * 60, context: 'CRM -> QB')
      render :soap => {'tns:sendRequestXMLResult' => request}
    end

    def receive_response
      QBWC.log("-" * 60, context: 'QB -> CRM')
      QBWC.log("RECEIVE RESPONSE FROM QUICKBOOKS - BEGIN", context: 'QB -> CRM')
      QBWC.log("Session Ticket: #{params[:ticket]}", context: 'QB -> CRM')
      
      if params[:hresult]
        QBWC.log("ERROR RECEIVED FROM QUICKBOOKS", context: 'QB -> CRM', level: :error)
        QBWC.log("HRESULT Error Code: #{params[:hresult]}", context: 'QB -> CRM', level: :error)
        QBWC.log("Error Message: #{params[:message]}", context: 'QB -> CRM', level: :error)
        @session.error = params[:message]
        @session.status_code = params[:hresult]
        @session.status_severity = 'Error'
      else
        response_size = params[:response].to_s.length
        QBWC.log("Response successfully received from QuickBooks Desktop - Response Size: #{response_size} bytes", context: 'QB -> CRM')
        QBWC.log("Response XML: #{params[:response]}", context: 'QB -> CRM', level: :debug) if QBWC.log_requests_and_responses
      end
      @session.response = params[:response]
      
      result = (QBWC::on_error == 'continueOnError' || @session.error.nil?) ? @session.progress : -1
      QBWC.log("Sync Progress: #{result}% | Has Error: #{@session.error ? 'YES' : 'NO'}", context: 'QB -> CRM')
      QBWC.log("RECEIVE RESPONSE FROM QUICKBOOKS - END", context: 'QB -> CRM')
      QBWC.log("-" * 60, context: 'QB -> CRM')
      render :soap => {'tns:receiveResponseXMLResult' => result}
    end

    def close_connection
      QBWC.log("=" * 60, context: 'CLOSE_CONNECTION')
      QBWC.log("CLOSE CONNECTION - SESSION COMPLETED", context: 'CLOSE_CONNECTION')
      QBWC.log("Session Ticket: #{params[:ticket]}", context: 'CLOSE_CONNECTION')
      QBWC.log("QuickBooks sync session completed successfully - Destroying session", context: 'CLOSE_CONNECTION')
      @session.destroy
      QBWC.log("Session destroyed - Connection closed with QuickBooks Web Connector", context: 'CLOSE_CONNECTION')
      QBWC.log("=" * 60, context: 'CLOSE_CONNECTION')
      render :soap => {'tns:closeConnectionResult' => 'OK'}
    end

    def connection_error
      QBWC.log("=" * 60, context: 'CONNECTION_ERROR', level: :error)
      QBWC.log("CONNECTION ERROR - QUICKBOOKS COMMUNICATION FAILED", context: 'CONNECTION_ERROR', level: :error)
      QBWC.log("Session Ticket: #{params[:ticket]}", context: 'CONNECTION_ERROR', level: :error)
      QBWC.log("HRESULT Error Code: #{params[:hresult]}", context: 'CONNECTION_ERROR', level: :error)
      QBWC.log("Error Message: #{params[:message]}", context: 'CONNECTION_ERROR', level: :error)
      @session.destroy
      QBWC.log("Session destroyed due to connection error", context: 'CONNECTION_ERROR', level: :error)
      QBWC.log("=" * 60, context: 'CONNECTION_ERROR', level: :error)
      render :soap => {'tns:connectionErrorResult' => 'done'}
    end

    def get_last_error
      QBWC.log("GetLastError called - Session Ticket: #{params[:ticket]}, Last Error: #{@session.error || 'No error'}", context: 'GET_LAST_ERROR')
      render :soap => {'tns:getLastErrorResult' => @session.error || ''}
    end

    def app_name
      "#{Rails.application.class.try(:module_parent_name) || Rails.application.class.parent_name} #{Rails.env}"
    end

    def file_id
      '90A44FB5-33D9-4815-AC85-BC87A7E7D1EB'
    end

    protected

    def get_session(ticket = params[:ticket])
      QBWC.log("Looking up session in database - Ticket: #{ticket}", context: 'SESSION')
      @session = QBWC.storage_module::Session.get(ticket)
      if @session
        QBWC.log("Session found - User: #{@session.user}, Company: #{@session.company}, Progress: #{@session.progress}%", context: 'SESSION')
      else
        QBWC.log("Session NOT found for ticket: #{ticket}", context: 'SESSION', level: :warn)
      end
      @session
    end

    def save_session
      @session.save if @session
    end

    def server_version_response
    end

    def check_client_version
    end
  end
end
