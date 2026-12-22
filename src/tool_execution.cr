require "json"

module RosegoldDragon
  struct ToolExecution
    getter ok : Bool
    getter summary : String
    getter details : Hash(String, JSON::Any)
    getter done_requested : Bool

    def initialize(
      @ok : Bool,
      @summary : String,
      @details : Hash(String, JSON::Any) = {} of String => JSON::Any,
      @done_requested : Bool = false,
    )
    end
  end
end
