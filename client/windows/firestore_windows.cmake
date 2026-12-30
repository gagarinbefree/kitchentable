# Adapt the pinned FlutterFire Windows implementation in the build tree only.
# Fail on upstream changes rather than silently reverting to blocking UI reads.
get_target_property(plugin_dir cloud_firestore_plugin SOURCE_DIR)
set(src "${plugin_dir}/cloud_firestore_plugin.cpp")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${src}")
file(READ "${src}" code)
string(REPLACE "\r\n" "\n" code "${code}")

function(replace_region first last body)
  string(FIND "${code}" "${first}" start)
  string(FIND "${code}" "${last}" end)
  if(start LESS 0 OR end LESS_EQUAL start)
    message(FATAL_ERROR "Review the Windows Firestore transaction adapter for the new plugin")
  endif()
  string(SUBSTRING "${code}" 0 ${start} prefix)
  string(SUBSTRING "${code}" ${end} -1 suffix)
  set(code "${prefix}${body}${suffix}" PARENT_SCOPE)
endfunction()

# Release native clients when the engine unregisters the plugin. Otherwise
# their process-global map outlives Firebase's synchronization and logging.
replace_region("CloudFirestorePlugin::~CloudFirestorePlugin() {}"
  "Firestore* GetFirestoreFromPigeon(" [=[
CloudFirestorePlugin::~CloudFirestorePlugin() {
  firestoreInstances_.clear();
}

]=])

# No cross-thread transaction pointers or lifetime mutex are required.
replace_region("              {\n                auto entry =" "              flutter::EncodableMap map;\n              map.emplace(\"appName\"" "")
replace_region("  void ReleaseTransaction()" "  void SendDeadlineExceeded()" "")
replace_region("  TransactionResponse response_;" "  std::shared_ptr<EventSinkState> events_state_;\n  std::atomic<bool> reported_deadline_" [=[
 public:
  using Pump = TransactionPump<Transaction, InternalTransactionResult,
                               InternalTransactionCommand>;
  Pump response_;
 private:
]=])
replace_region("              const TransactionResponseStatus status" "                case TransactionResponseStatus::kTimedOut:" [=[
              const auto status = response_.WaitFor(
                  transaction, std::chrono::milliseconds(timeout_), resultType, commands);
              switch (status) {
]=])
string(REPLACE "case TransactionResponseStatus::" "case Pump::Status::" code "${code}")

replace_region("  Error error_code = Error::kErrorOk;\n  std::string error_message;\n  DocumentSnapshot snapshot;"
  "using firebase::firestore::DocumentReference;\nusing firebase::firestore::SetOptions;" [=[
  auto handler = transaction_handlers_.find(transaction_id);
  if (handler == transaction_handlers_.end() || !handler->second) {
    result(FlutterError("missing-transaction", "Transaction is no longer active"));
    return;
  }
  static_cast<TransactionStreamHandler*>(handler->second)->response_.Read(
      [reference, result = std::move(result)](Transaction* tx) mutable {
        if (!tx) {
          ReplyOnPlatformThread<InternalDocumentSnapshot>(result,
              FlutterError("missing-transaction", "Transaction expired or cancelled"));
          return;
        }
        Error error = Error::kErrorOk;
        std::string message;
        auto snapshot = tx->Get(reference, &error, &message);
        if (error != Error::kErrorOk) {
          EncodableMap details;
          details[EncodableValue("code")] = EncodableValue(CloudFirestorePlugin::GetErrorCode(error));
          details[EncodableValue("message")] = EncodableValue(message);
          ReplyOnPlatformThread<InternalDocumentSnapshot>(result,
              FlutterError("firebase_firestore", message, details));
        } else {
          ReplyOnPlatformThread<InternalDocumentSnapshot>(result, ParseDocumentSnapshot(
              snapshot, DocumentSnapshot::ServerTimestampBehavior::kDefault));
        }
      });
}

]=])
set(adapted "${CMAKE_CURRENT_BINARY_DIR}/cloud_firestore_async.cpp")
file(CONFIGURE OUTPUT "${adapted}" CONTENT "#include \"transaction_pump.h\"\n@code@" @ONLY)
get_target_property(sources cloud_firestore_plugin SOURCES)
list(REMOVE_ITEM sources "cloud_firestore_plugin.cpp")
set_property(TARGET cloud_firestore_plugin PROPERTY SOURCES "${sources}")
target_sources(cloud_firestore_plugin PRIVATE "${adapted}")
target_include_directories(cloud_firestore_plugin PRIVATE "${plugin_dir}" "${CMAKE_CURRENT_LIST_DIR}/runner")
