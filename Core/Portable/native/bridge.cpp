#include "bridge.h"
#include "InkFlowRimeNative.h"
#include <rime_api.h>
#include <rime/context.h>
#include <rime/filter.h>
#include <rime/gear/translator_commons.h>
#include <rime/key_table.h>
#include <rime/menu.h>
#include <rime/registry.h>
#include <rime/service.h>
#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {
RimeApi* api() { return rime_get_api(); }
std::atomic<int> deployment_status{0};
void deployment(void*, RimeSessionId, const char* type, const char* value) {
  if (std::strcmp(type, "deploy")) return;
  if (!std::strcmp(value, "success")) deployment_status.store(1);
  if (!std::strcmp(value, "failure")) deployment_status.store(-1);
}
struct Snapshot {
  std::string preedit;
  std::vector<std::string> texts;
  std::vector<std::string> comments;
  std::vector<IFPCandidate> candidates;
};
std::shared_ptr<rime::Menu> current_menu(uintptr_t id) {
  auto session = rime::Service::instance().GetSession(id);
  if (!session || !session->context()) return {};
  const auto& composition = session->context()->composition();
  return composition.empty() ? nullptr : composition.back().menu;
}

bool delete_syllable(uintptr_t id) {
  auto session = rime::Service::instance().GetSession(id);
  auto context = session ? session->context() : nullptr;
  if (!context || !context->IsComposing()) return false;
  const auto caret = context->caret_pos();
  const auto boundary = context->composition().GetConfirmedPosition();
  if (caret <= boundary) return false;
  auto candidate = context->GetSelectedCandidate();
  if (!candidate) return false;
  auto phrase = rime::As<rime::Phrase>(rime::Candidate::GetGenuineCandidate(candidate));
  if (!phrase) return false;
  const auto spans = phrase->spans();
  if (spans.end() != caret) return false;
  const auto stop = spans.PreviousStop(caret);
  return stop >= boundary && stop < caret && context->PopInput(caret - stop);
}

class ContextPromotion final : public rime::Filter {
 public:
  ContextPromotion(size_t source, size_t destination)
      : Filter(rime::Ticket{}), source_(source), destination_(destination) {}

  std::shared_ptr<rime::Translation> Apply(std::shared_ptr<rime::Translation> tail,
                                          rime::CandidateList* candidates) override {
    if (destination_ < source_ && source_ < candidates->size()) {
      auto first = candidates->begin();
      std::rotate(first + destination_, first + source_, first + source_ + 1);
    }
    return tail;
  }

 private:
  size_t source_;
  size_t destination_;
};

struct Context {
  RimeContext value{};
  Context() { RIME_STRUCT_INIT(RimeContext, value); }
  ~Context() { api()->free_context(&value); }
};
struct Config {
  RimeConfig value{};
  ~Config() { if (value.ptr) api()->config_close(&value); }
};
char* duplicate(const char* value) {
  char* copy = static_cast<char*>(std::malloc(std::strlen(value) + 1));
  if (copy) std::strcpy(copy, value);
  return copy;
}
struct Commit {
  RimeCommit value{};
  Commit() { RIME_STRUCT_INIT(RimeCommit, value); }
  ~Commit() { api()->free_commit(&value); }
};
const char* text(const char* value) { return value ? value : ""; }
}

extern "C" const char* ifp_version() { return api()->get_version(); }

extern "C" int ifp_initialize(const char* shared, const char* user, const char* cache) {
  try {
    RimeTraits traits{};
    RIME_STRUCT_INIT(RimeTraits, traits);
    traits.shared_data_dir = shared;
    traits.user_data_dir = user;
    traits.staging_dir = cache;
    traits.prebuilt_data_dir = cache;
    traits.distribution_name = "InkFlow";
    traits.distribution_code_name = "inkflow";
    traits.distribution_version = "1.0";
    traits.app_name = "rime.inkflow";
    traits.min_log_level = 2;
    traits.log_dir = "";
    static const char* modules[] = {"default", "deployer", "lua", nullptr};
    traits.modules = modules;
    api()->setup(&traits);
    api()->initialize(&traits);
    IFRegisterRimeNativeComponents();
    if (!api()->find_module("lua") ||
        !rime::Registry::instance().Find("inkflow_mixed_personal")) {
      api()->finalize();
      return -1;
    }
    return 0;
  } catch (...) {
    try { api()->finalize(); } catch (...) {}
    return -3;
  }
}
extern "C" int ifp_finalize(void) {
  try { api()->finalize(); return 0; } catch (...) { return -3; }
}
extern "C" int ifp_prepare(void) {
  try {
    deployment_status.store(0);
    api()->set_notification_handler(deployment, nullptr);
    if (api()->start_maintenance(1)) api()->join_maintenance_thread();
    api()->set_notification_handler(nullptr, nullptr);
    return deployment_status.load() == 1 ? 0 : -1;
  } catch (...) {
    try { api()->set_notification_handler(nullptr, nullptr); } catch (...) {}
    return -3;
  }
}
extern "C" int ifp_session_create(const char* schema, uintptr_t* session) {
  RimeSessionId id = 0;
  try {
    Config config;
    if (!api()->schema_open(schema, &config.value)) return -2;
    const char* configured_id = api()->config_get_cstring(&config.value, "schema/schema_id");
    if (!configured_id || std::strcmp(configured_id, schema) != 0) return -2;
    id = api()->create_session();
    if (!id) return -1;
    if (!api()->select_schema(id, schema)) {
      api()->destroy_session(id);
      return -2;
    }
    *session = id;
    return 0;
  } catch (...) {
    if (id) { try { api()->destroy_session(id); } catch (...) {} }
    return -3;
  }
}
extern "C" int ifp_session_destroy(uintptr_t session) {
  try { return api()->destroy_session(session) ? 0 : -2; }
  catch (...) { return -3; }
}
extern "C" int ifp_process_key(uintptr_t session, int key, int modifiers, int* handled) {
  try {
    if (!api()->find_session(session)) return -2;
    if (key == XK_BackSpace && modifiers == kAltMask) {
      *handled = delete_syllable(session);
    } else {
      *handled = api()->process_key(session, key, modifiers) ? 1 : 0;
    }
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_clear(uintptr_t session) {
  try {
    if (!api()->find_session(session)) return -2;
    api()->clear_composition(session);
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_select_candidate(uintptr_t session, size_t index) {
  try {
    if (!api()->find_session(session)) return -2;
    return api()->select_candidate_on_current_page(session, index) ? 0 : -1;
  } catch (...) { return -3; }
}
extern "C" int ifp_change_page(uintptr_t session, int backward, int* changed) {
  try {
    if (!api()->find_session(session)) return -2;
    *changed = api()->change_page(session, backward != 0) ? 1 : 0;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_snapshot(uintptr_t session, IFPSnapshot* result) {
  try {
    if (!api()->find_session(session)) return -2;
    Context context;
    if (!api()->get_context(session, &context.value)) return -1;
    const auto& c = context.value;
    auto owned = std::make_unique<Snapshot>();
    owned->preedit = text(c.composition.preedit);
    for (int i = 0; i < c.menu.num_candidates; ++i) {
      owned->texts.emplace_back(text(c.menu.candidates[i].text));
      owned->comments.emplace_back(text(c.menu.candidates[i].comment));
    }
    for (size_t i = 0; i < owned->texts.size(); ++i)
      owned->candidates.push_back({owned->texts[i].c_str(), owned->comments[i].c_str()});
    *result = {owned->preedit.c_str(), static_cast<size_t>(c.composition.cursor_pos),
               static_cast<size_t>(c.composition.sel_start), static_cast<size_t>(c.composition.sel_end),
               owned->candidates.data(), owned->candidates.size(), c.menu.page_no,
               c.menu.highlighted_candidate_index, c.menu.is_last_page, owned.get()};
    owned.release();
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_context_window(uintptr_t session, IFPSnapshot* result) {
  try {
    auto menu = current_menu(session);
    if (!menu) return 0;
    std::unique_ptr<rime::Page> page(menu->CreatePage(9, 0));
    if (!page) return 0;
    auto owned = std::make_unique<Snapshot>();
    for (const auto& candidate : page->candidates) owned->texts.push_back(candidate->text());
    for (const auto& word : owned->texts) owned->candidates.push_back({word.c_str(), nullptr});
    result->candidates = owned->candidates.data();
    result->candidate_count = owned->candidates.size();
    result->owner = owned.release();
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_promote_context_candidate(uintptr_t session, size_t source, size_t destination) {
  try {
    auto menu = current_menu(session);
    if (!menu || source >= menu->candidate_count() || destination >= source) return -1;
    ContextPromotion promotion(source, destination);
    menu->AddFilter(&promotion);
    return 0;
  } catch (...) { return -3; }
}
extern "C" void ifp_snapshot_free(IFPSnapshot* snapshot) {
  delete static_cast<Snapshot*>(snapshot->owner);
  *snapshot = {};
}
extern "C" int ifp_take_commit(uintptr_t session, char** result) {
  try {
    if (!api()->find_session(session)) return -2;
    Commit commit;
    if (!api()->get_commit(session, &commit.value)) return 0;
    char* copy = duplicate(text(commit.value.text));
    if (!copy) return -1;
    *result = copy;
    return 0;
  } catch (...) { return -3; }
}
extern "C" void ifp_string_free(char* value) { std::free(value); }
extern "C" int ifp_get_input(uintptr_t session, char** result) {
  try {
    if (!api()->find_session(session)) return -2;
    char* copy = duplicate(text(api()->get_input(session)));
    if (!copy) return -1;
    *result = copy;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_get_caret_pos(uintptr_t session, size_t* caret) {
  try {
    if (!api()->find_session(session)) return -2;
    *caret = api()->get_caret_pos(session);
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_highlight_candidate(uintptr_t session, size_t index, int* handled) {
  try {
    if (!api()->find_session(session)) return -2;
    *handled = api()->highlight_candidate_on_current_page(session, index) ? 1 : 0;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_commit_composition(uintptr_t session, int* handled) {
  try {
    if (!api()->find_session(session)) return -2;
    *handled = api()->commit_composition(session) ? 1 : 0;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_set_option(uintptr_t session, const char* option, int value) {
  try {
    if (!api()->find_session(session)) return -2;
    api()->set_option(session, option, value != 0);
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_get_option(uintptr_t session, const char* option, int* value) {
  try {
    if (!api()->find_session(session)) return -2;
    *value = api()->get_option(session, option) ? 1 : 0;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_call(uintptr_t session, const char* request, size_t capacity, char** result) {
  try {
    if (!api()->find_session(session)) return -2;
    api()->set_property(session, "inkflow_result", "");
    api()->set_property(session, "inkflow_request", request);
    api()->set_property(session, "inkflow_request", "");
    std::string buffer(capacity + 1, '\0');
    const bool read = api()->get_property(session, "inkflow_result", buffer.data(), buffer.size() - 1);
    api()->set_property(session, "inkflow_result", "");
    if (!read) return 0;
    const size_t end = buffer.find('\0');
    if (end >= buffer.size() - 1) return 0;
    char* copy = duplicate(buffer.c_str());
    if (!copy) return -1;
    *result = copy;
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_apply_schema_patch(uintptr_t session, const char* schema, const char* yaml,
                                      const char* const* paths, size_t count, int* outcome) {
  try {
    if (!api()->find_session(session)) return -2;
    Config config;
    if (!api()->schema_open(schema, &config.value)) { *outcome = 1; return -1; }
    Config patch;
    if (!api()->config_init(&patch.value)) { *outcome = 2; return -1; }
    if (!api()->config_load_string(&patch.value, yaml)) { *outcome = 3; return -1; }
    std::vector<std::pair<const char*, RimeConfig>> originals;
    bool patched = true;
    for (size_t i = 0; i < count; ++i) {
      RimeConfig original{}, replacement{};
      if (!api()->config_get_item(&config.value, paths[i], &original)) { patched = false; break; }
      originals.emplace_back(paths[i], original);
      if (!api()->config_get_item(&patch.value, paths[i], &replacement)) { patched = false; break; }
      const bool changed = api()->config_set_item(&config.value, paths[i], &replacement);
      api()->config_close(&replacement);
      if (!changed) { patched = false; break; }
    }
    const bool selected = patched && api()->select_schema(session, schema);
    bool restored = true;
    for (auto it = originals.rbegin(); it != originals.rend(); ++it) {
      if (!api()->config_set_item(&config.value, it->first, &it->second)) restored = false;
      api()->config_close(&it->second);
    }
    *outcome = (patched ? 1 : 0) | (selected ? 2 : 0) | (restored ? 4 : 0);
    return 0;
  } catch (...) { return -3; }
}
extern "C" int ifp_personal_data_snapshot(const char* root, const char* name, const char* file, int restore) {
  return IFPersonalDataSnapshot(root, name, file, restore) == 0 ? 0 : -1;
}
