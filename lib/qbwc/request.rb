class QBWC::Request

  attr_reader   :request, :response_proc

  def initialize(request)
    QBWC.logger_info("Creating new QBXML Request - Input type: #{request.class}", context: 'REQUEST(Preparing XML data in CRM)')
    #Handle Cases for a request passed in as a Hash or String
    #If it's a hash verify that it is properly wrapped with qbxml_msg_rq and xml_attributes for on_error events
    #Allow strings of QBXML to be passed in directly. 
    case
    when request.is_a?(Hash)
      QBWC.logger_info("Request is Hash - Keys: #{request.keys.join(', ')}", context: 'REQUEST(Preparing XML data in CRM)')
      request = self.class.wrap_request(request)
      @request = QBWC.parser.to_qbxml(request, {:validate => true})
    when request.is_a?(String)
      QBWC.logger_info("Request is raw QBXML String - Length: #{request.length} bytes", context: 'REQUEST(Preparing XML data in CRM)')
      @request = request
    else
      raise "Request '#{request}' must be a Hash or a String."
    end
    QBWC.logger_info("QBXML Request created successfully - Final size: #{@request.to_s.length} bytes", context: 'REQUEST(Preparing XML data in CRM)')
  end

  def to_qbxml
    QBWC.parser.to_qbxml(request)
  end

  def to_hash
    hash = QBWC.parser.from_qbxml(@request.to_s)["qbxml"]["qbxml_msgs_rq"]
    hash.except('xml_attributes')
  end

  # Wrap a Hash request with qbxml_msgs_rq, if it's not already.
  def self.wrap_request(request)
    return request if request.keys.include?(:qbxml_msgs_rq)
    wrapped_request = { :qbxml_msgs_rq => {:xml_attributes => {"onError"=> QBWC::on_error } } }
    wrapped_request[:qbxml_msgs_rq] = wrapped_request[:qbxml_msgs_rq].merge(request)
    return wrapped_request
  end

end
