import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/option
import gleam/string
import spillway/nack
import spillway/sequencing
import spillway/session_logic
import spillway/signals
import spillway/summary
import unitest

pub fn main() -> Nil {
  unitest.main()
}

// ─────────────────────────────────────────────────────────────────────────────
// Sequencing Tests
// ─────────────────────────────────────────────────────────────────────────────

pub fn new_sequence_state_starts_at_zero_test() {
  let state = sequencing.new()
  assert sequencing.current_sn(state) == 0
  assert sequencing.current_msn(state) == 0
  assert sequencing.client_count(state) == 0
}

pub fn client_join_test() {
  let state = sequencing.new()
  let state = sequencing.client_join(state, "client-1", 0)

  assert sequencing.client_count(state) == 1
  assert sequencing.is_client_connected(state, "client-1") == True
  assert sequencing.is_client_connected(state, "client-2") == False
}

pub fn assign_sequence_number_test() {
  let state = sequencing.new()
  let state = sequencing.client_join(state, "client-1", 0)

  let assert Ok(sequencing.SequenceAssignment(new_state, assigned_sn, msn)) =
    sequencing.assign_sequence_number(state, "client-1", 1, 0)

  assert assigned_sn == 1
  assert msn == 0
  assert sequencing.current_sn(new_state) == 1
}

pub fn multiple_ops_increment_sn_test() {
  let state = sequencing.new()
  let state = sequencing.client_join(state, "client-1", 0)

  let assert Ok(sequencing.SequenceAssignment(state, sn, _)) =
    sequencing.assign_sequence_number(state, "client-1", 1, 0)
  assert sn == 1

  let assert Ok(sequencing.SequenceAssignment(state, sn, _)) =
    sequencing.assign_sequence_number(state, "client-1", 2, 1)
  assert sn == 2

  assert sequencing.current_sn(state) == 2
}

pub fn invalid_csn_rejected_test() {
  let state = sequencing.new()
  let state = sequencing.client_join(state, "client-1", 0)

  let assert Ok(sequencing.SequenceAssignment(state, _, _)) =
    sequencing.assign_sequence_number(state, "client-1", 1, 0)

  case sequencing.assign_sequence_number(state, "client-1", 1, 1) {
    Error(sequencing.InvalidCsn(_, _)) -> Nil
    other ->
      panic as { "Expected InvalidCsn error, got: " <> string.inspect(other) }
  }
}

pub fn client_leave_test() {
  let state = sequencing.new()
  let state = sequencing.client_join(state, "client-1", 0)
  let state = sequencing.client_join(state, "client-2", 0)

  assert sequencing.client_count(state) == 2

  let state = sequencing.client_leave(state, "client-1")

  assert sequencing.client_count(state) == 1
  assert sequencing.is_client_connected(state, "client-1") == False
  assert sequencing.is_client_connected(state, "client-2") == True
}

pub fn msn_tracks_minimum_rsn_across_clients_test() {
  let state = sequencing.new()

  let state = sequencing.client_join(state, "client-1", 0)

  let assert Ok(sequencing.SequenceAssignment(state, _, msn)) =
    sequencing.assign_sequence_number(state, "client-1", 1, 0)
  assert msn == 0

  let state = sequencing.client_join(state, "client-2", 1)

  let assert Ok(sequencing.SequenceAssignment(state, _, msn)) =
    sequencing.assign_sequence_number(state, "client-2", 1, 1)
  assert msn == 0

  let assert Ok(sequencing.SequenceAssignment(_, _, msn)) =
    sequencing.assign_sequence_number(state, "client-1", 2, 2)
  assert msn == 1
}

// ─────────────────────────────────────────────────────────────────────────────
// Session Logic Tests
// ─────────────────────────────────────────────────────────────────────────────

// -- Feature Negotiation --

pub fn negotiate_features_both_support_test() {
  let server = dict.from_list([#("submit_signals_v2", True)])
  let client = dict.from_list([#("submit_signals_v2", True)])

  let result = session_logic.negotiate_features(server, client)
  assert dict.get(result, "submit_signals_v2") == Ok(True)
}

pub fn negotiate_features_client_declines_test() {
  let server = dict.from_list([#("submit_signals_v2", True)])
  let client = dict.from_list([#("submit_signals_v2", False)])

  let result = session_logic.negotiate_features(server, client)
  assert dict.get(result, "submit_signals_v2") == Ok(False)
}

pub fn negotiate_features_client_unspecified_test() {
  let server = dict.from_list([#("submit_signals_v2", True)])
  let client = dict.new()

  let result = session_logic.negotiate_features(server, client)
  assert dict.get(result, "submit_signals_v2") == Ok(True)
}

// -- Version Negotiation --

pub fn negotiate_version_match_test() {
  let result = session_logic.negotiate_version(["^0.1.0", "^1.0.0"], ["^0.1.0"])
  assert result == "0.1.0"
}

pub fn negotiate_version_1_0_test() {
  let result = session_logic.negotiate_version(["^0.1.0", "^1.0.0"], ["^1.0.0"])
  assert result == "1.0.0"
}

pub fn negotiate_version_fallback_test() {
  let result = session_logic.negotiate_version(["^0.1.0", "^1.0.0"], ["^2.0.0"])
  assert result == "0.1.0"
}

pub fn negotiate_version_empty_client_test() {
  let result = session_logic.negotiate_version(["^0.1.0", "^1.0.0"], [])
  assert result == "0.1.0"
}

// -- Validate Summarize Contents --

pub fn validate_summarize_contents_all_present_test() {
  let assert Ok(_) =
    json.parse(
      "{\"handle\":\"h1\",\"message\":\"msg\",\"parents\":[],\"head\":\"sha\"}",
      summary.summarize_contents_decoder(),
    )
  Nil
}

pub fn validate_summarize_contents_missing_fields_test() {
  case json.parse("{\"handle\":\"h1\"}", summary.summarize_contents_decoder()) {
    Error(json.UnableToDecode([_, _, _])) -> Nil
    _ -> panic as "Expected errors for message, parents, and head"
  }
}

// -- Determine Signal Recipients --

pub fn signal_recipients_broadcast_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.None,
      option.None,
      option.None,
      ["sender", "a", "b", "c"],
    )
  assert result == ["a", "b", "c"]
}

pub fn signal_recipients_targeted_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.Some(["a", "c"]),
      option.None,
      option.None,
      ["sender", "a", "b", "c"],
    )
  assert result == ["a", "c"]
}

pub fn signal_recipients_ignored_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.None,
      option.Some(["b"]),
      option.None,
      ["sender", "a", "b", "c"],
    )
  assert result == ["a", "c"]
}

pub fn signal_recipients_single_target_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.None,
      option.None,
      option.Some("b"),
      ["sender", "a", "b", "c"],
    )
  assert result == ["b"]
}

pub fn signal_recipients_single_target_is_sender_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.None,
      option.None,
      option.Some("sender"),
      ["sender", "a", "b"],
    )
  assert result == []
}

pub fn signal_recipients_targeted_excludes_sender_test() {
  let result =
    session_logic.determine_signal_recipients(
      "sender",
      option.Some(["sender", "a"]),
      option.None,
      option.None,
      ["sender", "a", "b"],
    )
  assert result == ["a"]
}

// -- Add To History --

pub fn add_to_history_prepends_test() {
  let history = [2, 1]
  let result = session_logic.add_to_history(3, history, 10)
  assert result == [3, 2, 1]
}

pub fn add_to_history_trims_to_max_test() {
  let history = [3, 2, 1]
  let result = session_logic.add_to_history(4, history, 3)
  assert result == [4, 3, 2]
}

// ─────────────────────────────────────────────────────────────────────────────
// Nack Tests
// ─────────────────────────────────────────────────────────────────────────────

pub fn nack_unknown_client_test() {
  let n = nack.unknown_client("client-42")
  assert n.content.code == 400
  assert n.content.message == "Unknown client: client-42"
  assert n.sequence_number == -1
}

pub fn nack_read_only_client_test() {
  let n = nack.read_only_client(option.None)
  assert n.content.code == 400
  assert n.content.message == "Client is in read-only mode"
}

pub fn nack_invalid_csn_test() {
  let n = nack.invalid_csn(5, 3, option.None)
  assert n.content.code == 400
  assert string.contains(n.content.message, "5") == True
  assert string.contains(n.content.message, "3") == True
}

pub fn nack_invalid_rsn_test() {
  let n = nack.invalid_rsn(10, 5, option.None)
  assert n.content.code == 400
  assert string.contains(n.content.message, "10") == True
  assert string.contains(n.content.message, "5") == True
}

pub fn nack_error_type_roundtrip_test() {
  assert {
      nack.nack_error_type_to_string(nack.BadRequestError)
      |> nack.nack_error_type_from_string()
    }
    == Ok(nack.BadRequestError)

  assert {
      nack.nack_error_type_to_string(nack.ThrottlingError)
      |> nack.nack_error_type_from_string()
    }
    == Ok(nack.ThrottlingError)
}

// ─────────────────────────────────────────────────────────────────────────────
// Signal Normalization Tests
// ─────────────────────────────────────────────────────────────────────────────

pub fn normalize_v2_signal_test() {
  let assert Ok(result) =
    json.parse(
      "{\"content\":\"hello\",\"type\":\"myType\",\"clientConnectionNumber\":42}",
      signals.decoder(decode.string),
    )
  assert result.signal_type == option.Some("myType")
  assert result.client_connection_number == option.Some(42)
  assert result.target_client_id == option.None
}

pub fn normalize_v1_signal_test() {
  let assert Ok(result) =
    json.parse(
      "{\"address\":\"\",\"contents\":{\"type\":\"v1Type\",\"content\":\"data\"},\"clientBroadcastSignalSequenceNumber\":7}",
      signals.decoder(decode.string),
    )
  assert result.signal_type == option.Some("v1Type")
  assert result.client_connection_number == option.Some(7)
  assert result.targeted_clients == option.None
}

pub fn normalize_v2_envelope_signal_test() {
  let assert Ok(result) =
    json.parse(
      "{\"signal\":{\"content\":\"payload\",\"type\":\"sigType\"},\"targetedClients\":[\"a\",\"b\"]}",
      signals.decoder(decode.string),
    )
  assert result.signal_type == option.Some("sigType")
  assert result.targeted_clients == option.Some(["a", "b"])
}

pub fn normalized_to_json_carries_type_and_targeting_test() {
  let assert Ok(signal) =
    json.parse(
      "{\"content\":\"payload\",\"type\":\"cursor\",\"targetedClients\":[\"c2\"]}",
      signals.decoder(decode.string),
    )
  let output = signals.normalized_to_json(signal, json.string) |> json.to_string
  assert { json.parse(output, decode.at(["type"], decode.string)) }
    == Ok("cursor")
  assert {
      json.parse(
        output,
        decode.at(["targetedClients"], decode.list(decode.string)),
      )
    }
    == Ok(["c2"])
}

pub fn build_summary_ack_shape_test() {
  let output =
    session_logic.build_summary_ack("handle-1", 10, 5, 1000) |> json.to_string
  assert { json.parse(output, decode.at(["sequenceNumber"], decode.int)) }
    == Ok(11)
  assert {
      json.parse(output, decode.at(["referenceSequenceNumber"], decode.int))
    }
    == Ok(10)
  assert { json.parse(output, decode.at(["type"], decode.string)) }
    == Ok("summaryAck")
}
