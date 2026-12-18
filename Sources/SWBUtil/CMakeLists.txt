#[[
This source file is part of the Swift open source project

Copyright (c) 2014 - 2025 Apple Inc. and the Swift project authors
Licensed under Apache License v2.0 with Runtime Library Exception

See http://swift.org/LICENSE.txt for license information
See http://swift.org/CONTRIBUTORS.txt for Swift project authors
]]

add_library(SWBUtil
  Architecture.swift
  ArgumentSplitting.swift
  Array.swift
  ArtifactInfo.swift
  AsyncCache.swift
  AsyncFlatteningSequence.swift
  AsyncIteratorProtocol.swift
  AsyncOperationQueue.swift
  AsyncSingleValueCache.swift
  AsyncStreamController.swift
  ByteCount.swift
  ByteString.swift
  Cache.swift
  Collection.swift
  CollectionDifferenceExtensions.swift
  CountedSet.swift
  CSV.swift
  Debugger.swift
  DependencyInfo.swift
  DiagnosticsEngine.swift
  Dictionary.swift
  Diff.swift
  Dispatch+Async.swift
  Duration.swift
  ElapsedTimer.swift
  EmptyState.swift
  Environment.swift
  EnvironmentKey.swift
  EnvironmentHelpers.swift
  Error.swift
  FileDescriptor.swift
  FileHandle+Async.swift
  FilesSignature.swift
  fnmatch.swift
  FSProxy.swift
  GraphAlgorithms.swift
  HashContext.swift
  Headermap.swift
  HeavyCache.swift
  IndexStore.swift
  InFlightTasks.swift
  Int.swift
  InterningArena.swift
  InvalidatedPathSet.swift
  IO.swift
  JSONEncoder.swift
  KeyValueStorage.swift
  LazyCache.swift
  Library.swift
  LineReader.swift
  LLVMTriple.swift
  Lock.swift
  MachO.swift
  Math.swift
  Misc+Async.swift
  Misc.swift
  MsgPack.swift
  MsgPackSerialization.swift
  NamedTemporaryDirectory.swift
  Optional.swift
  OrderedDictionary.swift
  OrderedSet.swift
  OSLog.swift
  OutputByteStream.swift
  Pair.swift
  Path.swift
  PathWindows.swift
  PbxCp.swift
  PipeIO.swift
  PipeIO+Epoll.swift
  PipeIO+KQueue.swift
  PipeIO+Unix.swift
  PipeIO+Windows.swift
  PluginManager.swift
  PluginManagerCommon.swift
  POSIX.swift
  PrefixMapper.swift
  Process+Async.swift
  Process.swift
  ProcessController+Subprocess.swift
  ProcessController.swift
  ProcessInfo.swift
  Promise.swift
  PropertyList.swift
  Queue.swift
  RateLimiter.swift
  Ref.swift
  RegEx.swift
  Registry.swift
  ResponseFiles.swift
  Result.swift
  ScopedKeepAliveCache.swift
  Serialization.swift
  Signatures.swift
  Static.swift
  Statistics.swift
  String.swift
  SWBDispatch.swift
  TAPIFileList.swift
  UniqueSerialization.swift
  UnsafeSendableDelayedInitializationWrapper.swift
  URL.swift
  UserDefaults.swift
  Version.swift
  VFS.swift
  WaitCondition.swift
  WeakRef.swift
  Win32.swift
  Win32Error.swift
  XCBuildDataArchive.swift
  Xcode.swift)
set_target_properties(SWBUtil PROPERTIES
  Swift_LANGUAGE_VERSION 5)
target_link_libraries(SWBUtil PUBLIC
  SWBCSupport
  SWBLibc
  ArgumentParser
  SwiftCollections::DequeModule
  SwiftCollections::OrderedCollections
  $<$<NOT:$<PLATFORM_ID:Darwin>>:SwiftSystem::SystemPackage>)
if(TARGET SwiftSubprocess::Subprocess)
  target_link_libraries(SWBUtil PUBLIC
    SwiftSubprocess::Subprocess)
endif()

set_target_properties(SWBUtil PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})

set_property(GLOBAL APPEND PROPERTY SWIFTBUILD_EXPORTS SWBUtil)

install(TARGETS SWBUtil
    ARCHIVE DESTINATION "${SwiftBuild_INSTALL_LIBDIR}")
