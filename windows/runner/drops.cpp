#include "drops.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <ole2.h>
#include <shellapi.h>

#include <memory>
#include <string>
#include <utility>

#include "utils.h"

namespace {

class Drops : public IDropTarget {
 public:
  explicit Drops(flutter::BinaryMessenger* messenger)
      : channel_(messenger, "merganser/drops",
                 &flutter::StandardMethodCodec::GetInstance()) {}
  virtual ~Drops() = default;

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
    if (id == IID_IUnknown || id == IID_IDropTarget) {
      *out = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return ::InterlockedIncrement(&count_);
  }

  ULONG STDMETHODCALLTYPE Release() override {
    ULONG left = ::InterlockedDecrement(&count_);
    if (left == 0) delete this;
    return left;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD keys,
                                      POINTL point, DWORD* effect) override {
    FORMATETC files = Files();
    held_ = data->QueryGetData(&files) == S_OK;
    if (held_) Over(true);
    return DragOver(keys, point, effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD keys, POINTL point,
                                     DWORD* effect) override {
    // Never a move: the other program would delete the folder.
    *effect = held_ ? (*effect & (DROPEFFECT_COPY | DROPEFFECT_LINK))
                    : DROPEFFECT_NONE;
    if (*effect & DROPEFFECT_COPY) *effect = DROPEFFECT_COPY;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (held_) Over(false);
    held_ = false;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD keys, POINTL point,
                                 DWORD* effect) override {
    DragOver(keys, point, effect);
    DragLeave();
    FORMATETC files = Files();
    STGMEDIUM medium;
    if (data->GetData(&files, &medium) != S_OK) return S_OK;
    flutter::EncodableList paths;
    HDROP drop = static_cast<HDROP>(medium.hGlobal);
    UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; i++) {
      UINT length = ::DragQueryFileW(drop, i, nullptr, 0);
      std::wstring path(length + 1, L'\0');
      ::DragQueryFileW(drop, i, path.data(), length + 1);
      paths.push_back(flutter::EncodableValue(Utf8FromUtf16(path.c_str())));
    }
    ::ReleaseStgMedium(&medium);
    channel_.InvokeMethod("drop", std::make_unique<flutter::EncodableValue>(
                                      std::move(paths)));
    return S_OK;
  }

 private:
  static FORMATETC Files() {
    return {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  }

  void Over(bool on) {
    channel_.InvokeMethod("over",
                          std::make_unique<flutter::EncodableValue>(on));
  }

  flutter::MethodChannel<flutter::EncodableValue> channel_;
  LONG count_ = 1;
  bool held_ = false;
};

}  // namespace

void TakeDrops(HWND view, flutter::BinaryMessenger* messenger) {
  if (FAILED(::OleInitialize(nullptr))) return;
  Drops* drops = new Drops(messenger);
  ::RegisterDragDrop(view, drops);
  // The window keeps it from here on.
  drops->Release();
}

void LeaveDrops(HWND view) { ::RevokeDragDrop(view); }
