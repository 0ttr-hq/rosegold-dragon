require "http/client"
require "json"
require "uri"

module RosegoldDragon
  module Brain
    class ClientError < Exception; end

    struct ChatMessage
      include JSON::Serializable

      getter role : String
      getter content : String

      def initialize(@role : String, @content : String)
      end
    end

    struct CompletionResult
      getter content : String
      getter raw_body : String
      getter prompt_tokens : Int32
      getter completion_tokens : Int32
      getter latency_ms : Int64
      getter model : String

      def initialize(
        @content : String,
        @raw_body : String,
        @prompt_tokens : Int32,
        @completion_tokens : Int32,
        @latency_ms : Int64,
        @model : String,
      )
      end
    end

    class Client
      getter base_url : String
      getter model : String
      getter api_key : String?

      def initialize(
        @base_url : String,
        @model : String,
        api_key : String? = nil,
        @timeout_seconds : Int32 = 60,
      )
        resolved = api_key
        resolved = ENV["MAGNITUDE_API_KEY"]? if resolved.nil? || resolved.empty?
        @api_key = (resolved && !resolved.empty?) ? resolved : nil
      end

      def complete(
        messages : Array(ChatMessage),
        temperature : Float64 = 0.0,
        max_tokens : Int32 = 512,
      ) : CompletionResult
        endpoint = "#{@base_url.rstrip("/")}/chat/completions"
        uri = URI.parse(endpoint)

        headers = HTTP::Headers{
          "Content-Type" => "application/json",
          "Accept"       => "application/json",
        }
        if key = @api_key
          headers["Authorization"] = "Bearer #{key}"
        end

        payload = JSON.build do |json|
          json.object do
            json.field "model", @model
            json.field "messages", messages
            json.field "temperature", temperature
            json.field "max_tokens", max_tokens
            json.field "reasoning_effort", "none"
            json.field "response_format" do
              json.object do
                json.field "type", "json_object"
              end
            end
          end
        end

        started = Time.instant
        response = HTTP::Client.new(uri) do |http|
          http.connect_timeout = 10.seconds
          http.read_timeout = @timeout_seconds.seconds
          http.post(uri.request_target, headers: headers, body: payload)
        end
        latency_ms = (Time.instant - started).total_milliseconds.round.to_i64

        unless response.success?
          raise ClientError.new("LLM request failed with HTTP #{response.status_code}: #{response.body}")
        end

        parse_response(response.body, latency_ms)
      rescue ex : ClientError
        raise ex
      rescue ex
        raise ClientError.new("LLM request error: #{ex.message}")
      end

      private def parse_response(raw_body : String, latency_ms : Int64) : CompletionResult
        parsed = JSON.parse(raw_body)
        choices = parsed["choices"]?.try(&.as_a?)
        raise ClientError.new("LLM response missing choices array") unless choices && !choices.empty?

        message = choices[0]["message"]?.try(&.as_h?)
        raise ClientError.new("LLM response missing message object") unless message

        content = message["content"]?.try(&.as_s?) || ""
        if content.strip.empty? && message.has_key?("tool_calls")
          content = JSON.build do |json|
            json.object do
              json.field "tool_calls", message["tool_calls"]
            end
          end
        end

        usage = parsed["usage"]?.try(&.as_h?)
        prompt_tokens = usage.try(&.["prompt_tokens"]?).try(&.as_i?) || 0
        completion_tokens = usage.try(&.["completion_tokens"]?).try(&.as_i?) || 0
        model_name = parsed["model"]?.try(&.as_s?) || @model

        CompletionResult.new(
          content: content,
          raw_body: raw_body,
          prompt_tokens: prompt_tokens,
          completion_tokens: completion_tokens,
          latency_ms: latency_ms,
          model: model_name,
        )
      rescue ex : JSON::ParseException
        raise ClientError.new("Failed to parse LLM JSON response: #{ex.message}")
      end
    end
  end
end
