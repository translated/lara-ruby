# frozen_string_literal: true

require "faraday"
require "faraday/multipart"
require "json"
require "openssl"
require "base64"
require "digest"
require "uri"
require "monitor"

module Lara
  # This class is used to interact with Lara via the REST API.

  class Client
    DEFAULT_BASE_URL = "https://api.laratranslate.com"
    DEFAULT_EVALUATE_READ_TIMEOUT = 45 * 60
    # Image translation with reasoning is not streamed, so it can take as long as text reasoning.
    DEFAULT_REASONING_READ_TIMEOUT = 32 * 60

    def initialize(auth_method, base_url: DEFAULT_BASE_URL, connection_timeout: nil,
                   read_timeout: nil, session_id: nil)
      case auth_method
      when Credentials
        @credentials = auth_method
        @auth_token = nil
      when AuthToken
        @credentials = nil
        @auth_token = auth_method
      else
        raise ArgumentError, "auth_method must be Credentials or AuthToken"
      end

      @base_url = base_url.to_s.sub(%r{/+$}, "")
      @connection_timeout = connection_timeout
      @read_timeout = read_timeout
      @session_id = session_id
      @extra_headers = {}
      @auth_mutex = Monitor.new

      @connection = build_connection
    end

    attr_reader :base_url

    # Sets an extra header
    # @param name [String] Header name
    # @param value [String] Header value
    def set_extra_header(name, value)
      @extra_headers[name] = value
    end

    # Sends a GET request to the Lara API.
    # @param path [String] The path to send the request to.
    # @param params [Hash,nil] The parameters to send with the request.
    # @param headers [Hash,nil] Additional headers to include in the request.
    # @return [Hash, Array, String, nil] The JSON 'content' from the API or CSV body for csv responses.
    def get(path, params: nil, headers: nil)
      request(:get, path, body: nil, headers: headers, params: params)
    end

    # Retrieves a collection using pagination metadata from the response headers.
    # @yield [Hash] Converts each resource to its SDK model
    # @return [Lara::Models::CollectionResult]
    def get_collection(path, params: nil)
      items, headers = request(:get, path, params: params, with_metadata: true)
      total = integer_header(headers, "x-total-count", minimum: 0)
      raise LaraError, "Missing or invalid X-Total-Count response header" if total.nil?

      Lara::Models::CollectionResult.new(
        items: block_given? ? items.map { |item| yield item } : items,
        total: total,
        page: integer_header(headers, "x-page", minimum: 1),
        size: integer_header(headers, "x-page-size", minimum: 1)
      )
    end

    # Sends a POST request to the Lara API.
    # @param params [Hash,nil] URL query parameters.
    # @param path [String] The path to send the request to.
    # @param body [Hash,nil] The parameters to send with the request.
    # @param files [Hash,nil] The files to send with the request. If present, request will be sent as multipart/form-data.
    # @param headers [Hash,nil] Additional headers to include in the request.
    # @param raw_response [Boolean] If true, returns the raw response body (useful for binary data like images).
    # @yield [Hash] Each partial JSON result from the stream (if streaming)
    # @return [Hash, Array, String, nil] The JSON 'content' from the API, CSV body, or raw bytes.
    def post(path, body: nil, files: nil, headers: nil, raw_response: false, params: nil, &callback)
      request(:post, path, body: body, files: files, headers: headers, params: params, raw_response: raw_response,
              &callback)
    end

    # Sends a PUT request to the Lara API.
    # @param path [String] The path to send the request to.
    # @param body [Hash,nil] The parameters to send with the request.
    # @param files [Hash,nil] The files to send with the request. If present, request will be sent as multipart/form-data.
    # @param headers [Hash,nil] Additional headers to include in the request.
    # @return [Hash, Array, String, nil] The JSON 'content' from the API or CSV body for csv responses.
    def put(path, body: nil, files: nil, headers: nil)
      request(:put, path, body: body, files: files, headers: headers)
    end

    # Sends a DELETE request to the Lara API.
    # @param path [String] The path to send the request to.
    # @param params [Hash,nil] The parameters to send with the request.
    # @param headers [Hash,nil] Additional headers to include in the request.
    # @return [Hash, Array, String, nil] The JSON 'content' from the API or CSV body for csv responses.
    def delete(path, params: nil, body: nil, headers: nil)
      request(:delete, path, body: body, headers: headers, params: params)
    end

    private

    def integer_header(headers, name, minimum:)
      value = headers.find { |key, _| key.downcase == name }&.last
      return nil unless value.is_a?(String)

      value = value.gsub(/\A[ \t]+|[ \t]+\z/, "")
      return nil unless value.match?(/\A[0-9]+\z/)

      number = value.to_i
      number if number >= minimum
    end

    def request(method, path, body: nil, files: nil, headers: nil, params: nil,
                raw_response: false, with_metadata: false, &callback)
      file_positions = (files || {}).each_with_object({}) do |(name, file), positions|
        next unless file.respond_to?(:pos) && file.respond_to?(:seek)

        begin
          positions[name] = file.pos
        rescue IOError, SystemCallError
          # Non-seekable uploads can still be sent once.
        end
      end
      ensure_valid_token

      make_request(method, path, body: body, files: files, headers: headers, params: params,
                                 raw_response: raw_response, with_metadata: with_metadata,
                                 &callback)
    rescue LaraApiError => e
      raise unless e.status_code == 401

      @auth_mutex.synchronize { refresh_or_reauthenticate }
      # Multipart encoding consumed the files; replay their original bytes.
      file_positions.each { |name, position| files[name].seek(position) }
      make_request(method, path, body: body, files: files, headers: headers, params: params,
                                 raw_response: raw_response, with_metadata: with_metadata,
                                 &callback)
    end

    def ensure_valid_token
      @auth_mutex.synchronize do
        return if @auth_token && !@auth_token.token_expired?

        refresh_or_reauthenticate
      end
    end

    def refresh_or_reauthenticate
      if @auth_token&.refresh_token
        begin
          do_refresh
          return
        rescue StandardError
          raise unless @credentials
        end
      end

      if @credentials
        @auth_token = authenticate
        return
      end

      raise LaraError, "No authentication method available for token renewal"
    end

    def authenticate
      path = "/v2/auth"
      method = "POST"
      timestamp = Time.now.utc.strftime("%a, %d %b %Y %H:%M:%S GMT")

      body = { id: @credentials&.access_key_id }
      body_json = body.to_json
      content_md5 = Digest::MD5.hexdigest(body_json)

      headers = {
        "Date" => timestamp,
        "X-Lara-SDK-Name" => "lara-ruby",
        "X-Lara-SDK-Version" => Lara::VERSION,
        "Content-Type" => "application/json",
        "Content-MD5" => content_md5,
        "Authorization" => "Lara:#{generate_hmac_signature(method, path, content_md5,
                                                           'application/json', timestamp)}"
      }

      headers["X-Lara-Auth-Session-Id"] = @session_id if @session_id && !@session_id.empty?

      response = @connection.post(path) do |req|
        req.headers = headers
        req.body = body_json
      end

      raise LaraApiError.from_response(response) unless response.success?

      data = JSON.parse(response.body)
      refresh_token_value = response.headers["x-lara-refresh-token"]

      AuthToken.new(data["token"], refresh_token_value)
    end

    def do_refresh
      raise LaraError, "No refresh token available" unless @auth_token&.refresh_token

      response = @connection.post("/v2/auth/refresh") do |req|
        req.headers = {
          "Date" => Time.now.utc.strftime("%a, %d %b %Y %H:%M:%S GMT"),
          "X-Lara-SDK-Name" => "lara-ruby",
          "X-Lara-SDK-Version" => Lara::VERSION,
          "Authorization" => "Bearer #{@auth_token.refresh_token}"
        }
      end

      raise LaraApiError.from_response(response) unless response.success?

      data = JSON.parse(response.body)
      refresh_token_value = response.headers["x-lara-refresh-token"]

      @auth_token = AuthToken.new(data["token"], refresh_token_value)
    end

    def make_request(method, path, body: nil, files: nil, headers: nil, params: nil,
                     raw_response: false, with_metadata: false, &callback)
      path = "/#{path}" unless path.start_with?("/")
      request_headers = build_request_headers(body, files, headers)

      # Make the API call
      response = if files&.any?
                   @connection.post(path) do |req|
                     req.options.read_timeout ||= DEFAULT_REASONING_READ_TIMEOUT if reasoning_form?(body)
                     req.headers.merge!(request_headers)
                     req.params = params if params
                     req.body = body.is_a?(Hash) ? body.dup : {}
                     files.each { |key, value| req.body[key] = value }
                   end
                 else
                   evaluate = method == :post && path == "/v2/evaluate"
                   connection = @connection
                   connection = batch_evaluate_connection if evaluate && body.is_a?(Array) && @read_timeout.nil?
                   connection.send(method, path) do |req|
                     if evaluate && body.is_a?(Hash)
                       req.options.read_timeout ||= DEFAULT_EVALUATE_READ_TIMEOUT
                     end
                     req.headers.merge!(request_headers)
                     req.params = params if params
                     req.body = body.to_json if json_body?(body)
                   end
                 end

      raise LaraApiError.from_response(response) unless response.success?

      return [parse_json(response.body), response.headers] if with_metadata

      return response.body if raw_response

      content_type = response.headers["content-type"] || response.headers["Content-Type"]
      return response.body if content_type&.include?("text/csv") || content_type&.include?("application/xml")

      if callback || streamed_translation?(path, body)
        parse_stream_response(response.body, &callback)
      else
        parse_json(response.body)
      end
    end

    def parse_json(body)
      return {} if body.nil? || body.empty?

      JSON.parse(body)
    end

    def parse_stream_response(body, &block)
      return {} if body.nil? || body.empty?

      buffer = ""
      last_result = nil

      body.each_line do |line|
        buffer += line
        next unless line.end_with?("\n")

        trimmed_line = buffer.strip
        buffer = ""

        next if trimmed_line.empty?

        begin
          result = JSON.parse(trimmed_line)
          block&.call(result)
          last_result = result
        rescue JSON::ParserError
          next
        end
      end

      if !buffer.empty? && buffer.strip != ""
        begin
          result = JSON.parse(buffer.strip)
          block&.call(result)
          last_result = result
        rescue JSON::ParserError
        end
      end

      last_result || {}
    end

    def build_request_headers(body, files, extra_headers)
      timestamp = Time.now.utc.strftime("%a, %d %b %Y %H:%M:%S GMT")

      headers = {
        "Date" => timestamp,
        "X-Lara-SDK-Name" => "lara-ruby",
        "X-Lara-SDK-Version" => Lara::VERSION,
        "Authorization" => "Bearer #{@auth_token&.token}",
        **@extra_headers
      }

      headers.merge!(extra_headers) if extra_headers

      if !files&.any? && json_body?(body)
        headers["Content-Type"] = "application/json"
      end

      headers
    end

    # Only text translation streams NDJSON; documents and images answer with one JSON body.
    def streamed_translation?(path, body)
      URI.parse(path).path == "/v2/translate" && body.is_a?(Hash) && body[:reasoning]
    end

    # Image translation with reasoning sends a multipart form and is not streamed.
    def reasoning_form?(body)
      body.is_a?(Hash) && body[:reasoning] == "true"
    end

    def json_body?(body)
      body.is_a?(Array) || (body.is_a?(Hash) && !body.empty?)
    end

    def batch_evaluate_connection
      # Faraday skips nil request timeouts, so clear Net::HTTP's default on the transport itself.
      @batch_evaluate_connection ||= build_connection do |http|
        http.read_timeout = nil if http.respond_to?(:read_timeout=)
      end
    end

    def build_connection(&configure_adapter)
      Faraday.new(url: @base_url) do |conn|
        conn.request :multipart
        conn.request :url_encoded
        conn.adapter Faraday.default_adapter, &configure_adapter
        conn.options.open_timeout = @connection_timeout if @connection_timeout
        conn.options.read_timeout = @read_timeout if @read_timeout
      end
    end

    def generate_hmac_signature(method, path, content_md5, content_type, timestamp)
      string_to_sign = [
        method.to_s.upcase,
        path,
        content_md5,
        content_type,
        timestamp
      ].join("\n")

      digest = OpenSSL::HMAC.digest("sha256", @credentials&.access_key_secret || "", string_to_sign)
      Base64.strict_encode64(digest)
    end
  end
end
