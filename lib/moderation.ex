defmodule Bonfire.Data.Social.Moderation do
  @moduledoc """
  A record of one moderation action (a lock, a hide, a ban, …), for the moderation log.

  Holds nothing of its own: its `Activity` says who acted (subject), the action (verb) and on what (object), its `named` mixin holds the reason, and its boundary and feed publishes decide who reads it and in which log. Not an `Edge`, since an `Edge` would repeat the subject and object and make each (subject, object) pair unique, whereas lock, unlock and lock again are three records.
  """
  use Needle.Virtual,
    otp_app: :bonfire_data_social,
    table_id: "40DERAT10NREC0RDW1THREAS0N",
    source: "bonfire_data_social_moderation"

  alias Bonfire.Data.Social.Moderation
  alias Needle.Changesets

  virtual_schema do
  end

  def changeset(moderation \\ %Moderation{}, params),
    do: Changesets.cast(moderation, params, [])
end

defmodule Bonfire.Data.Social.Moderation.Migration do
  @moduledoc false
  import Needle.Migration
  alias Bonfire.Data.Social.Moderation

  # a view only, with no unique index: unlike a `Flag`, the same person acting on the same thing twice is two records
  def migrate_moderation(), do: migrate_virtual(Moderation)
end
