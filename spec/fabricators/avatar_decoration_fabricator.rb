# frozen_string_literal: true

Fabricator(:avatar_decoration) do
  name     { sequence(:name) { |i| "decoration_#{i}" } }
  approved { true }
  host     nil
  image    { file_fixture('emojo.png').open }
end
