require "./inventory_mgr"

module RosegoldDragon
  module Skills
    module Shield
      def self.has_equipped?(bot) : Bool
        bot.inventory.off_hand.name == "shield"
      end

      {% if @top_level.has_constant?("Rosegold") %}
        def self.equip_offhand(bot) : Bool
          return true if has_equipped?(bot)
          return false if bot.inventory.count("shield") <= 0

          prev_main = bot.main_hand.empty? ? nil : bot.main_hand.name

          # First attempt: pick shield into main hand and swap_hands.
          if bot.inventory.pick("shield")
            bot.stop_digging
            bot.wait_tick if bot.connected?
            begin
              bot.swap_hands(5.seconds)
            rescue
              # Fall back to player menu click swap below.
            end
          end

          unless has_equipped?(bot)
            menu = bot.client.inventory_menu
            shield_slot = (menu.inventory_slots + menu.hotbar_window_slots).find do |ws|
              ws.name == "shield"
            end
            if shield_slot
              menu.send_click(shield_slot.slot_number, 0, :click)
              bot.wait_tick if bot.connected?
              menu.send_click(Rosegold::PlayerMenu::OFF_HAND, 0, :click)
              bot.wait_tick if bot.connected?
              unless menu.cursor.empty?
                menu.send_click(shield_slot.slot_number, 0, :click)
              end
              bot.wait_ticks(2) if bot.connected?
            end
          end

          if prev_main && prev_main != "shield"
            bot.inventory.pick(prev_main)
          else
            InventoryMgr.equip_best_weapon(bot)
          end

          has_equipped?(bot)
        end

        def self.raise(bot) : Bool
          return false unless has_equipped?(bot) || equip_offhand(bot)
          bot.stop_digging
          bot.wait_tick if bot.connected?
          bot.start_using_hand(:off_hand)
          true
        end

        def self.lower(bot) : Nil
          return unless bot.connected?
          bot.stop_using_hand
          bot.wait_tick if bot.connected?
        end
      {% end %}
    end
  end
end
