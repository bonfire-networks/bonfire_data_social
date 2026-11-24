defmodule Bonfire.Data.Social.Replied do
  use Needle.Mixin,
    otp_app: :bonfire_data_social,
    source: "bonfire_data_social_replied"

  # to query trees:
  use EctoMaterializedPath

  import Untangle

  alias Bonfire.Data.Social.Replied
  alias Ecto.Changeset
  alias Needle.Pointer

  mixin_schema do
    # what object or activity are we replying to
    belongs_to(:reply_to, Pointer)

    # what discussion thread we're in, if any
    belongs_to(:thread, Pointer)

    # Kept updated by triggers
    field(:direct_replies_count, :integer, default: 0)
    field(:nested_replies_count, :integer, default: 0)

    # auto-generated from the two others (direct replies + nested replies.)
    field(:total_replies_count, :integer)

    # default is important here
    field(:path, EctoMaterializedPath.UIDs, default: [])
  end

  @cast [:reply_to_id, :thread_id]

  # @required [:reply_to_id]

  def changeset(replied \\ %Replied{}, attrs)

  # for replies
  def changeset(replied, %{reply_to: %{replied: %{id: _} = replied_to}} = attrs) do
    # EctoMaterializedPath needs the Replied struct
    changeset(replied, Map.put(attrs, :reply_to, replied_to))
  end

  def changeset(
        replied,
        %{reply_to: %Replied{id: reply_to_id} = replied_to} = attrs
      ) do
    debug(
      "Replied - recording reply_to #{inspect(reply_to_id)} in thread #{inspect(attrs[:thread_id])}"
    )

    replied
    # |> Changeset.validate_required(@required)
    |> Changeset.cast(Map.put(attrs, :reply_to_id, reply_to_id), @cast)
    |> Changeset.assoc_constraint(:reply_to)
    # set tree path (powered by EctoMaterializedPath)
    |> make_child_of(replied_to)
  end

  def changeset(_replied, %{reply_to_id: reply_to_id} = attrs)
      when not is_nil(reply_to_id) do
    error(
      "Replied: you must pass the struct of the object being replied to, an ID is not enough, got: #{inspect(attrs)}"
    )

    raise "Could not record the reply."
  end

  # for top-level posts only
  def changeset(replied, attrs) do
    debug("Replied - recording a top level post")

    Changeset.cast(replied, attrs, @cast)
  end
end

defmodule Bonfire.Data.Social.Replied.Migration do
  @moduledoc false
  use Ecto.Migration
  use Needle.Migration.Indexable
  alias Bonfire.Data.Social.Replied

  @table Replied.__schema__(:source)
  # counts in this case are stored in same table as data being counted
  @trigger_table @table

  def create_fun,
    do: """
    create or replace function "#{@table}_update" ()
    returns trigger
    language plpgsql
    as $$
    declare
    begin
      -- An UPDATE that moves a reply (eg. under a parent that arrived after it) takes away what the OLD row counted, then counts the NEW row, as a delete followed by an insert would
      if (TG_OP = 'DELETE' or TG_OP = 'UPDATE') then
        -- Decrement the number of replies of the thing being replied to
        update "#{@table}"
          set direct_replies_count = direct_replies_count - 1
          where id = OLD.reply_to_id;
        -- Decrement the number of nested replies of the thread being replied to
        update "#{@table}"
          set nested_replies_count = nested_replies_count - 1
          where id  = OLD.thread_id
            and id != OLD.reply_to_id;
        -- Decrement the number of nested replies of each of the parents in the reply tree path, except for the path ids that were already updated above
        update "#{@table}"
          set nested_replies_count = nested_replies_count - 1
          where id  = ANY(OLD.path)
            and id != OLD.reply_to_id
            and id != OLD.thread_id;
      end if;
      if (TG_OP = 'INSERT' or TG_OP = 'UPDATE') then
        -- Increment the number of direct replies of the thing being replied to
        update "#{@table}"
          set direct_replies_count = direct_replies_count + 1
          where id = NEW.reply_to_id;
        -- Increment the number of nested replies of the thread being replied to
        update "#{@table}"
          set nested_replies_count = nested_replies_count + 1
          where id  = NEW.thread_id
            and id != NEW.reply_to_id;
        -- Increment the number of nested replies of each of the parents in the reply tree path,
        -- except when the path id is the same as NEW.id, or was already updated above
        update "#{@table}"
          set nested_replies_count = nested_replies_count + 1
          where id  = ANY(NEW.path)
            and id != NEW.id
            and id != NEW.reply_to_id
            and id != NEW.thread_id;
      end if;
      return NULL;
    end;
    $$;
    """

  # only the columns the counts depend on, so the trigger's own updates of the counts don't fire it again
  @trigger_events "insert or delete or update of reply_to_id, thread_id, path"

  def create_trigger(events \\ @trigger_events),
    do: """
    create trigger "#{@table}_trigger"
    after #{events} on "#{@trigger_table}"
    for each row execute procedure "#{@table}_update"();
    """

  @drop_fun ~s[drop function if exists "#{@table}_update" CASCADE]
  @drop_trigger ~s[drop trigger if exists "#{@table}_trigger" ON "#{@trigger_table}"]

  @doc "Recounts replies when a reply moves, by firing the trigger on updates too (see `create_fun/0`)."
  def add_update_trigger do
    Ecto.Migration.execute(create_fun())
    Ecto.Migration.execute(@drop_trigger)
    Ecto.Migration.execute(create_trigger())
  end

  def drop_update_trigger do
    Ecto.Migration.execute(@drop_trigger)
    Ecto.Migration.execute(create_trigger("insert or delete"))
  end

  @generated_total_column "total_replies_count bigint GENERATED ALWAYS AS (direct_replies_count + nested_replies_count) STORED"

  def migrate_functions do
    # this has the appearance of being muddled, but it's not
    Ecto.Migration.execute(create_fun(), @drop_fun)
    # to replace if changed
    Ecto.Migration.execute(@drop_trigger, @drop_trigger)
    Ecto.Migration.execute(create_trigger(), @drop_trigger)
  end

  # create_replied_table/{0, 1}

  defp make_replied_table(exprs) do
    quote do
      import Needle.Migration

      Needle.Migration.create_mixin_table unquote(@table) do
        add_pointer(:reply_to_id, :strong)
        add_pointer(:thread_id, :strong)

        Ecto.Migration.add(:path, {:array, :uuid}, default: [], null: false)

        Ecto.Migration.add(:direct_replies_count, :bigint,
          null: false,
          default: 0
        )

        Ecto.Migration.add(:nested_replies_count, :bigint,
          null: false,
          default: 0
        )

        unquote_splicing(exprs)
      end

      Bonfire.Data.Social.Replied.Migration.add_replied_indexes()
    end
  end

  def add_replied_indexes do
    create_index_for_pointer(@table, :reply_to_id)
    create_index_for_pointer(@table, :thread_id)
  end

  @path_index "#{@table}_path_gin_index"

  @doc """
  GIN index on the materialized `path`, which `EctoMaterializedPath` queries with array containment (`path @> ?`) to load a thread's descendants.

  Loading a thread ORs that containment with `thread_id` / `reply_to_id` lookups, and Postgres can only build a BitmapOr when every branch is indexable, so without this the btree indexes on the other two branches go unused too, and the whole thing becomes a sequential scan of the table
  before ~24 joins and a per-row boundary check.
  """
  def add_replied_path_index do
    concurrently =
      if System.get_env("DB_MIGRATE_INDEXES_CONCURRENTLY") != "false",
        do: "CONCURRENTLY",
        else: ""

    execute(
      "CREATE INDEX #{concurrently} IF NOT EXISTS #{@path_index} ON #{@table} USING gin (path);"
    )
  end

  def drop_replied_path_index do
    execute("DROP INDEX IF EXISTS #{@path_index};")
  end

  @count_sort_index "#{@table}_total_replies_count_sort_index"

  @doc """
  Index in the order of a reply count sort (`desc_nulls_last` on `total_replies_count`), only over posts with replies, which are the only ones a reply-count feed lists. The feed can then walk it from the most replied and stop at the page limit, instead of sorting every post in the time window.
  """
  def add_count_sort_index do
    concurrently =
      if System.get_env("DB_MIGRATE_INDEXES_CONCURRENTLY") != "false",
        do: "CONCURRENTLY",
        else: ""

    execute(
      "CREATE INDEX #{concurrently} IF NOT EXISTS #{@count_sort_index} ON #{@table} (total_replies_count DESC NULLS LAST) WHERE total_replies_count > 0;"
    )
  end

  def drop_count_sort_index do
    execute("DROP INDEX IF EXISTS #{@count_sort_index};")
  end

  def add_generated_total_column do
    execute("ALTER TABLE #{@table} ADD COLUMN IF NOT EXISTS " <> @generated_total_column)
  end

  defmacro create_replied_table(), do: make_replied_table([])
  defmacro create_replied_table(do: {_, _, body}), do: make_replied_table(body)

  # drop_replied_table/0

  def drop_replied_table(), do: drop_mixin_table(Replied)

  # migrate_replied/{0, 1}

  defp mcd(:up) do
    make_replied_table([])

    # Ecto.Migration.flush()
    # migrate_functions() # put this in your app's migration instead
  end

  defp mcd(:down) do
    quote do
      Bonfire.Data.Social.Replied.Migration.migrate_functions()
      Bonfire.Data.Social.Replied.Migration.drop_replied_table()
    end
  end

  defmacro migrate_replied() do
    quote do
      if Ecto.Migration.direction() == :up,
        do: unquote(mcd(:up)),
        else: unquote(mcd(:down))
    end
  end

  defmacro migrate_replied(dir), do: mcd(dir)
end
