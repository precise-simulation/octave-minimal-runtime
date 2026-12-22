#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#  define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#  define _DARWIN_C_SOURCE
#endif

#include "wasm3_extension_runtime.h"
#include "worker_protocol.h"
#include "worker_runtime_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0601
#  endif
#  define WIN32_LEAN_AND_MEAN
#  include <windows.h>
#else
#  include <errno.h>
#  include <fcntl.h>
#  include <poll.h>
#  include <signal.h>
#  include <spawn.h>
#  include <sys/resource.h>
#  include <sys/socket.h>
#  include <sys/types.h>
#  include <sys/wait.h>
#  include <time.h>
#  include <unistd.h>
#endif

#define WASM3_WORKER_STATE_MAGIC UINT32_C (0x57335753)
#define WASM3_WORKER_START_TIMEOUT_MS 5000u
#define WASM3_WORKER_CALL_TIMEOUT_MS 1000u
#define WASM3_WORKER_STOP_TIMEOUT_MS 250u
#define WASM3_WORKER_MAX_MODULE_BYTES (16u * 1024u * 1024u)

typedef struct
{
  uint32_t magic;
  uint64_t next_request_id;
  int dead;
  int timed_out;
#if defined(_WIN32)
  HANDLE pipe;
  HANDLE process;
  HANDLE thread;
  HANDLE job;
#else
  int socket_fd;
  pid_t process;
  int reaped;
#endif
} wasm3_worker_state;

static void
set_error (char *error_text, size_t error_capacity, const char *message)
{
  if (error_text && error_capacity)
    snprintf (error_text, error_capacity, "%s", message ? message : "unknown error");
}

static void
put_u16 (uint8_t *bytes, uint16_t value)
{
  bytes[0] = (uint8_t) (value >> 8);
  bytes[1] = (uint8_t) value;
}

static void
put_u32 (uint8_t *bytes, uint32_t value)
{
  bytes[0] = (uint8_t) (value >> 24);
  bytes[1] = (uint8_t) (value >> 16);
  bytes[2] = (uint8_t) (value >> 8);
  bytes[3] = (uint8_t) value;
}

static void
put_u64 (uint8_t *bytes, uint64_t value)
{
  put_u32 (bytes, (uint32_t) (value >> 32));
  put_u32 (bytes + 4, (uint32_t) value);
}

static uint64_t
get_u64 (const uint8_t *bytes)
{
  uint64_t high = ((uint64_t) bytes[0] << 24)
    | ((uint64_t) bytes[1] << 16) | ((uint64_t) bytes[2] << 8) | bytes[3];
  uint64_t low = ((uint64_t) bytes[4] << 24)
    | ((uint64_t) bytes[5] << 16) | ((uint64_t) bytes[6] << 8) | bytes[7];
  return (high << 32) | low;
}

#if defined(_WIN32)
static uint64_t
now_ms (void)
{
  return GetTickCount64 ();
}

static void
cancel_pending_io (HANDLE pipe, OVERLAPPED *operation)
{
  DWORD transferred = 0;
  (void) CancelIoEx (pipe, operation);
  (void) WaitForSingleObject (operation->hEvent, INFINITE);
  (void) GetOverlappedResult (pipe, operation, &transferred, FALSE);
}

static int
win_io (wasm3_worker_state *state, void *buffer, size_t length,
        int writing, uint64_t deadline)
{
  uint8_t *cursor = (uint8_t *) buffer;
  while (length)
    {
      OVERLAPPED overlapped;
      HANDLE event_handle;
      DWORD transferred = 0;
      DWORD request = length > 0x7fffffffu ? 0x7fffffffu : (DWORD) length;
      DWORD wait_ms;
      BOOL ok;
      uint64_t now = now_ms ();
      if (now >= deadline)
        return 0;
      wait_ms = (DWORD) ((deadline - now) > MAXDWORD - 1u
                         ? MAXDWORD - 1u : deadline - now);
      memset (&overlapped, 0, sizeof (overlapped));
      event_handle = CreateEventA (NULL, TRUE, FALSE, NULL);
      if (!event_handle)
        return 0;
      overlapped.hEvent = event_handle;
      ok = writing
        ? WriteFile (state->pipe, cursor, request, &transferred, &overlapped)
        : ReadFile (state->pipe, cursor, request, &transferred, &overlapped);
      if (!ok && GetLastError () == ERROR_IO_PENDING)
        {
          DWORD wait_result = WaitForSingleObject (event_handle, wait_ms);
          if (wait_result == WAIT_OBJECT_0)
            ok = GetOverlappedResult (state->pipe, &overlapped, &transferred, FALSE);
          else
            {
              cancel_pending_io (state->pipe, &overlapped);
              CloseHandle (event_handle);
              return 0;
            }
        }
      CloseHandle (event_handle);
      if (!ok || transferred == 0)
        return 0;
      cursor += transferred;
      length -= transferred;
    }
  return 1;
}

static int
worker_spawn (wasm3_worker_state *state, const char *path, uint64_t deadline)
{
  char pipe_name[160];
  char command_line[2048];
  STARTUPINFOA startup;
  PROCESS_INFORMATION process_info;
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
  OVERLAPPED connect_operation;
  HANDLE connect_event;
  BOOL connected;
  DWORD error;
  DWORD windows_directory_length;
  int environment_length;
  char child_environment[MAX_PATH + 64];
  char windows_directory[MAX_PATH];
  size_t path_length = strlen (path);
  int drive_absolute = path_length >= 3
    && ((path[0] >= 'A' && path[0] <= 'Z')
        || (path[0] >= 'a' && path[0] <= 'z'))
    && path[1] == ':' && (path[2] == '\\' || path[2] == '/');
  int unc_absolute = path_length >= 3 && path[0] == '\\' && path[1] == '\\';
  if ((!drive_absolute && !unc_absolute) || strchr (path, '"'))
    return 0;
  snprintf (pipe_name, sizeof (pipe_name),
            "\\\\.\\pipe\\wasm3-%lu-%llu-%p",
            (unsigned long) GetCurrentProcessId (),
            (unsigned long long) GetTickCount64 (), (void *) state);
  state->pipe = CreateNamedPipeA
    (pipe_name, PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED
                  | FILE_FLAG_FIRST_PIPE_INSTANCE,
     PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
     1, 65536, 65536, 0, NULL);
  if (state->pipe == INVALID_HANDLE_VALUE)
    return 0;
  connect_event = CreateEventA (NULL, TRUE, FALSE, NULL);
  if (!connect_event)
    return 0;
  memset (&connect_operation, 0, sizeof (connect_operation));
  connect_operation.hEvent = connect_event;
  connected = ConnectNamedPipe (state->pipe, &connect_operation);
  error = connected ? ERROR_SUCCESS : GetLastError ();
  if (!connected && error != ERROR_IO_PENDING && error != ERROR_PIPE_CONNECTED)
    {
      CloseHandle (connect_event);
      return 0;
    }
  if (connected || error == ERROR_PIPE_CONNECTED)
    SetEvent (connect_event);

  if (snprintf (command_line, sizeof (command_line), "\"%s\" --pipe \"%s\"",
                path, pipe_name) >= (int) sizeof (command_line))
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  memset (&startup, 0, sizeof (startup));
  startup.cb = sizeof (startup);
  windows_directory_length = GetWindowsDirectoryA
    (windows_directory, (UINT) sizeof (windows_directory));
  environment_length = windows_directory_length
    ? snprintf (child_environment, sizeof (child_environment),
                "SystemRoot=%s", windows_directory) : -1;
  if (!windows_directory_length
      || windows_directory_length >= sizeof (windows_directory)
      || environment_length < 0
      || (size_t) environment_length + 1u
           + sizeof ("WASM3_WORKER_CHILD=1") >= sizeof (child_environment))
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  memcpy (child_environment + environment_length + 1u,
          "WASM3_WORKER_CHILD=1", sizeof ("WASM3_WORKER_CHILD=1"));
  child_environment[environment_length + 1u
                    + sizeof ("WASM3_WORKER_CHILD=1")] = '\0';
  memset (&process_info, 0, sizeof (process_info));
  if (!CreateProcessA (path, command_line, NULL, NULL, FALSE,
                       CREATE_SUSPENDED | CREATE_NO_WINDOW, child_environment, NULL,
                       &startup, &process_info))
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  state->process = process_info.hProcess;
  state->thread = process_info.hThread;
  state->job = CreateJobObjectA (NULL, NULL);
  if (!state->job)
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  memset (&limits, 0, sizeof (limits));
  limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    | JOB_OBJECT_LIMIT_ACTIVE_PROCESS | JOB_OBJECT_LIMIT_PROCESS_MEMORY
    | JOB_OBJECT_LIMIT_PROCESS_TIME;
  limits.BasicLimitInformation.ActiveProcessLimit = 1;
  limits.BasicLimitInformation.PerProcessUserTimeLimit.QuadPart =
    INT64_C (100000000);
  limits.ProcessMemoryLimit = (SIZE_T) 128u * 1024u * 1024u;
  if (!SetInformationJobObject (state->job, JobObjectExtendedLimitInformation,
                                &limits, sizeof (limits))
      || !AssignProcessToJobObject (state->job, state->process))
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  if (ResumeThread (state->thread) == (DWORD) -1)
    {
      if (error == ERROR_IO_PENDING)
        cancel_pending_io (state->pipe, &connect_operation);
      CloseHandle (connect_event);
      return 0;
    }
  {
    uint64_t now = now_ms ();
    DWORD wait_ms = now >= deadline ? 0
      : (DWORD) ((deadline - now) > MAXDWORD - 1u
                 ? MAXDWORD - 1u : deadline - now);
    DWORD wait_result = WaitForSingleObject (connect_event, wait_ms);
    if (wait_result != WAIT_OBJECT_0)
      {
        if (wait_result == WAIT_TIMEOUT)
          state->timed_out = 1;
        cancel_pending_io (state->pipe, &connect_operation);
        CloseHandle (connect_event);
        return 0;
      }
  }
  if (error == ERROR_IO_PENDING
      && !GetOverlappedResult (state->pipe, &connect_operation, &error, FALSE))
    {
      CloseHandle (connect_event);
      return 0;
    }
  CloseHandle (connect_event);
  if (now_ms () >= deadline)
    {
      state->timed_out = 1;
      return 0;
    }
  return 1;
}

static void
worker_terminate (wasm3_worker_state *state)
{
  if (state->job)
    TerminateJobObject (state->job, 1);
  if (state->process)
    TerminateProcess (state->process, 1);
  if (state->process)
    WaitForSingleObject (state->process, INFINITE);
  if (state->pipe && state->pipe != INVALID_HANDLE_VALUE)
    {
      CloseHandle (state->pipe);
      state->pipe = INVALID_HANDLE_VALUE;
    }
  if (state->thread)
    CloseHandle (state->thread);
  if (state->process)
    CloseHandle (state->process);
  if (state->job)
    CloseHandle (state->job);
  state->thread = state->process = state->job = NULL;
  state->dead = 1;
}

static void
worker_stop (wasm3_worker_state *state)
{
  if (state->process)
    (void) WaitForSingleObject (state->process, WASM3_WORKER_STOP_TIMEOUT_MS);
  worker_terminate (state);
}

static int
worker_alive (wasm3_worker_state *state)
{
  return state->process
    && WaitForSingleObject (state->process, 0) == WAIT_TIMEOUT;
}

static int
worker_write (wasm3_worker_state *state, const void *buffer, size_t length,
              uint64_t deadline)
{
  return win_io (state, (void *) buffer, length, 1, deadline);
}

static int
worker_read (wasm3_worker_state *state, void *buffer, size_t length,
             uint64_t deadline)
{
  return win_io (state, buffer, length, 0, deadline);
}
#else
static uint64_t
now_ms (void)
{
  struct timespec now;
  if (clock_gettime (CLOCK_MONOTONIC, &now) != 0)
    return 0;
  return (uint64_t) now.tv_sec * 1000u + (uint64_t) now.tv_nsec / 1000000u;
}

static int
wait_socket (wasm3_worker_state *state, short events, uint64_t deadline)
{
  struct pollfd descriptor;
  for (;;)
    {
      uint64_t now = now_ms ();
      int timeout;
      int result;
      if (!now || now >= deadline)
        return 0;
      timeout = (int) ((deadline - now) > (uint64_t) 2147483647
                       ? 2147483647 : deadline - now);
      descriptor.fd = state->socket_fd;
      descriptor.events = events;
      descriptor.revents = 0;
      result = poll (&descriptor, 1, timeout);
      if (result < 0 && errno == EINTR)
        continue;
      if (result <= 0)
        return 0;
      if (descriptor.revents & (POLLERR | POLLNVAL))
        return 0;
      if (descriptor.revents & events)
        return 1;
      if (descriptor.revents & POLLHUP)
        return 0;
    }
}

static int
worker_spawn (wasm3_worker_state *state, const char *path, uint64_t deadline)
{
  int sockets[2] = { -1, -1 };
  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attributes;
  short flags = POSIX_SPAWN_SETPGROUP;
  pid_t child;
  int result;
  char *const arguments[] = { (char *) path, (char *) "--fd",
                              (char *) "3", NULL };
  char *const child_environment[] = { (char *) "WASM3_WORKER_CHILD=1", NULL };
  if (path[0] != '/')
    return 0;
  if (socketpair (AF_UNIX, SOCK_STREAM, 0, sockets) != 0)
    return 0;
  if (fcntl (sockets[0], F_SETFD, FD_CLOEXEC) != 0
      || fcntl (sockets[1], F_SETFD, FD_CLOEXEC) != 0)
    goto fail_socket;
  {
    int descriptor_flags = fcntl (sockets[0], F_GETFL, 0);
    if (descriptor_flags < 0
        || fcntl (sockets[0], F_SETFL, descriptor_flags | O_NONBLOCK) != 0)
      goto fail_socket;
  }
#if defined(SO_NOSIGPIPE)
  {
    int enabled = 1;
    (void) setsockopt (sockets[0], SOL_SOCKET, SO_NOSIGPIPE,
                       &enabled, sizeof (enabled));
    (void) setsockopt (sockets[1], SOL_SOCKET, SO_NOSIGPIPE,
                       &enabled, sizeof (enabled));
  }
#endif
  if (posix_spawn_file_actions_init (&actions) != 0)
    goto fail_socket;
  if (posix_spawnattr_init (&attributes) != 0)
    {
      posix_spawn_file_actions_destroy (&actions);
      goto fail_socket;
    }
  result = posix_spawn_file_actions_addclose (&actions, sockets[0]);
  if (!result)
    result = posix_spawn_file_actions_adddup2 (&actions, sockets[1], 3);
  if (!result && sockets[1] != 3)
    result = posix_spawn_file_actions_addclose (&actions, sockets[1]);
  if (!result)
    result = posix_spawnattr_setflags (&attributes, flags);
  if (!result)
    result = posix_spawnattr_setpgroup (&attributes, 0);
  if (!result)
    result = posix_spawn (&child, path, &actions, &attributes, arguments,
                          child_environment);
  posix_spawn_file_actions_destroy (&actions);
  posix_spawnattr_destroy (&attributes);
  if (result != 0)
    goto fail_socket;
  close (sockets[1]);
  state->socket_fd = sockets[0];
  state->process = child;
  if (now_ms () >= deadline)
    {
      state->timed_out = 1;
      return 0;
    }
  return 1;

fail_socket:
  close (sockets[0]);
  close (sockets[1]);
  return 0;
}

static void
worker_terminate (wasm3_worker_state *state)
{
  if (state->socket_fd >= 0)
    {
      close (state->socket_fd);
      state->socket_fd = -1;
    }
  if (state->process > 0)
    {
      int status;
      (void) kill (-state->process, SIGKILL);
      if (!state->reaped)
        {
          (void) kill (state->process, SIGKILL);
          while (waitpid (state->process, &status, 0) < 0 && errno == EINTR)
            ;
          state->reaped = 1;
        }
    }
  state->dead = 1;
}

static void
worker_stop (wasm3_worker_state *state)
{
  uint64_t deadline = now_ms () + WASM3_WORKER_STOP_TIMEOUT_MS;
  if (state->process > 0 && !state->reaped)
    {
      int status;
      pid_t result;
      do
        {
          result = waitpid (state->process, &status, WNOHANG);
          if (result == state->process)
            {
              state->reaped = 1;
              break;
            }
          if (result < 0 && errno != EINTR)
            break;
          if (now_ms () >= deadline)
            break;
          {
            struct timespec pause = { 0, 10000000 };
            (void) nanosleep (&pause, NULL);
          }
        }
      while (1);
    }
  worker_terminate (state);
}

static int
worker_alive (wasm3_worker_state *state)
{
  int status;
  pid_t result;
  if (state->reaped || state->process <= 0)
    return 0;
  do
    result = waitpid (state->process, &status, WNOHANG);
  while (result < 0 && errno == EINTR);
  if (result == 0)
    return 1;
  if (result == state->process || (result < 0 && errno == ECHILD))
    state->reaped = 1;
  return 0;
}

static int
worker_write (wasm3_worker_state *state, const void *buffer, size_t length,
              uint64_t deadline)
{
  const uint8_t *cursor = (const uint8_t *) buffer;
  while (length)
    {
      ssize_t transferred;
      int flags = 0;
#if defined(MSG_NOSIGNAL)
      flags |= MSG_NOSIGNAL;
#endif
      if (!wait_socket (state, POLLOUT, deadline))
        return 0;
      transferred = send (state->socket_fd, cursor, length, flags);
      if (transferred < 0 && errno == EINTR)
        continue;
      if (transferred < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
        continue;
      if (transferred <= 0)
        return 0;
      cursor += (size_t) transferred;
      length -= (size_t) transferred;
    }
  return 1;
}

static int
worker_read (wasm3_worker_state *state, void *buffer, size_t length,
             uint64_t deadline)
{
  uint8_t *cursor = (uint8_t *) buffer;
  while (length)
    {
      ssize_t transferred;
      if (!wait_socket (state, POLLIN, deadline))
        return 0;
      transferred = recv (state->socket_fd, cursor, length, 0);
      if (transferred < 0 && errno == EINTR)
        continue;
      if (transferred < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
        continue;
      if (transferred <= 0)
        return 0;
      cursor += (size_t) transferred;
      length -= (size_t) transferred;
    }
  return 1;
}
#endif

static wasm3_status
worker_request (wasm3_worker_state *state, uint16_t operation,
                const uint8_t *payload, uint32_t payload_length,
                uint8_t *response, uint32_t expected_response_length,
                uint64_t deadline, char *error_text, size_t error_capacity)
{
  uint8_t raw_header[WASM3_WORKER_HEADER_SIZE];
  wasm3_worker_header header;
  wasm3_worker_header response_header;
  uint8_t diagnostic[255];
  uint64_t request_id;
  int timed_out;
  const char *failure_message = "invalid worker response";
  if (!state || state->magic != WASM3_WORKER_STATE_MAGIC || state->dead
      || state->next_request_id == UINT64_MAX)
    {
      set_error (error_text, error_capacity, "WASM worker is unavailable");
      return WASM3_STATUS_IO_ERROR;
    }
  request_id = ++state->next_request_id;
  header.operation = operation;
  header.request_id = request_id;
  header.payload_length = payload_length;
  header.status = 0;
  if (!wasm3_worker_header_encode (raw_header, &header, 0))
    goto protocol_failure;
  if (!worker_write (state, raw_header, sizeof (raw_header), deadline))
    {
      failure_message = "could not write worker request header";
      goto protocol_failure;
    }
  if (payload_length && !worker_write (state, payload, payload_length, deadline))
    {
      failure_message = "could not write worker request payload";
      goto protocol_failure;
    }
  if (!worker_read (state, raw_header, sizeof (raw_header), deadline))
    {
      failure_message = "worker closed IPC before response header";
      goto protocol_failure;
    }
  if (!wasm3_worker_header_decode (&response_header, raw_header, 1))
    {
      failure_message = "worker returned an invalid response header";
      goto protocol_failure;
    }
  if (response_header.operation != operation
      || response_header.request_id != request_id)
    {
      failure_message = "worker response did not match the request";
      goto protocol_failure;
    }
  if (response_header.status != WASM3_STATUS_OK)
    {
      if (response_header.payload_length
          && !worker_read (state, diagnostic, response_header.payload_length,
                           deadline))
        {
          failure_message = "worker closed IPC during error diagnostic";
          goto protocol_failure;
        }
      if (response_header.payload_length
          && !wasm3_worker_utf8_valid (diagnostic, response_header.payload_length))
        {
          failure_message = "worker returned an invalid UTF-8 diagnostic";
          goto protocol_failure;
        }
      if (response_header.payload_length && error_text && error_capacity
          && response_header.payload_length < error_capacity)
        {
          memcpy (error_text, diagnostic, response_header.payload_length);
          error_text[response_header.payload_length] = '\0';
        }
      else
        set_error (error_text, error_capacity,
                   "WASM worker rejected the request");
      if ((operation == WASM3_WORKER_OP_SCALAR
           || operation == WASM3_WORKER_OP_ARRAY) && !worker_alive (state))
        {
          worker_terminate (state);
          set_error (error_text, error_capacity,
                     "WASM worker exited after returning an error");
          return WASM3_STATUS_IO_ERROR;
        }
      return (wasm3_status) response_header.status;
    }
  if (response_header.payload_length != expected_response_length)
    {
      failure_message = "worker response payload length did not match the request";
      goto protocol_failure;
    }
  if (expected_response_length
      && !worker_read (state, response, expected_response_length, deadline))
    {
      failure_message = "worker closed IPC during response payload";
      goto protocol_failure;
    }
  if (operation != WASM3_WORKER_OP_SHUTDOWN && !worker_alive (state))
    {
      worker_terminate (state);
      set_error (error_text, error_capacity,
                 "WASM worker exited after sending a response");
      return WASM3_STATUS_IO_ERROR;
    }
  return WASM3_STATUS_OK;

protocol_failure:
  timed_out = now_ms () >= deadline;
  worker_terminate (state);
  set_error (error_text, error_capacity,
             timed_out ? "WASM worker request deadline exceeded"
             : failure_message);
  return timed_out ? WASM3_STATUS_RESOURCE_LIMIT : WASM3_STATUS_IO_ERROR;
}

static wasm3_status
read_module (const char *path, uint8_t **bytes, uint32_t *size,
             char *error_text, size_t error_capacity)
{
  FILE *file;
  long file_size;
  uint8_t *buffer;
  *bytes = NULL;
  *size = 0;
  file = fopen (path, "rb");
  if (!file)
    {
      set_error (error_text, error_capacity, "could not open WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  if (fseek (file, 0, SEEK_END) != 0)
    {
      fclose (file);
      set_error (error_text, error_capacity, "could not seek WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  file_size = ftell (file);
  if (file_size <= 0)
    {
      fclose (file);
      set_error (error_text, error_capacity, "WASM module has an invalid size");
      return WASM3_STATUS_INVALID_MODULE;
    }
  if ((unsigned long) file_size > WASM3_WORKER_MAX_MODULE_BYTES)
    {
      fclose (file);
      set_error (error_text, error_capacity, "WASM module exceeds the 16 MiB limit");
      return WASM3_STATUS_RESOURCE_LIMIT;
    }
  if (fseek (file, 0, SEEK_SET) != 0)
    {
      fclose (file);
      set_error (error_text, error_capacity, "could not rewind WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  buffer = (uint8_t *) malloc ((size_t) file_size);
  if (!buffer)
    {
      fclose (file);
      set_error (error_text, error_capacity, "could not allocate WASM module bytes");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }
  if (fread (buffer, 1, (size_t) file_size, file) != (size_t) file_size)
    {
      fclose (file);
      free (buffer);
      set_error (error_text, error_capacity, "could not read complete WASM module");
      return WASM3_STATUS_IO_ERROR;
    }
  fclose (file);
  *bytes = buffer;
  *size = (uint32_t) file_size;
  return WASM3_STATUS_OK;
}

wasm3_status
wasm3_module_load (wasm3_module *module, const char *path,
                   char *error_text, size_t error_capacity)
{
  const char *worker_path;
  uint8_t *module_bytes = NULL;
  uint32_t module_size = 0;
  uint8_t *payload = NULL;
  wasm3_worker_state *state = NULL;
  wasm3_status status;
  size_t worker_path_length;
  uint64_t startup_deadline;
  if (!module || !path || !*path)
    {
      set_error (error_text, error_capacity, "invalid WASM module arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  memset (module, 0, sizeof (*module));
  status = read_module (path, &module_bytes, &module_size,
                        error_text, error_capacity);
  if (status != WASM3_STATUS_OK)
    return status;
  status = wasm3_validate_binary_policy (module_bytes, module_size,
                                         error_text, error_capacity);
  if (status != WASM3_STATUS_OK)
    {
      free (module_bytes);
      return status;
    }
  worker_path = getenv ("WASM3_WORKER_PATH");
  if (!worker_path || !*worker_path)
    {
      free (module_bytes);
      set_error (error_text, error_capacity,
                 "WASM3_WORKER_PATH must name the isolated worker executable");
      return WASM3_STATUS_IO_ERROR;
    }
  worker_path_length = strlen (worker_path);
  if (worker_path_length > 1024)
    {
      free (module_bytes);
      set_error (error_text, error_capacity, "WASM worker executable path is too long");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  state = (wasm3_worker_state *) calloc (1, sizeof (*state));
  if (!state)
    {
      free (module_bytes);
      set_error (error_text, error_capacity, "could not allocate WASM worker state");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }
#if defined(_WIN32)
  state->pipe = INVALID_HANDLE_VALUE;
#else
  state->socket_fd = -1;
#endif
  state->magic = WASM3_WORKER_STATE_MAGIC;
  startup_deadline = now_ms () + WASM3_WORKER_START_TIMEOUT_MS;
  if (!worker_spawn (state, worker_path, startup_deadline))
    {
      status = state->timed_out ? WASM3_STATUS_RESOURCE_LIMIT
        : WASM3_STATUS_IO_ERROR;
      worker_terminate (state);
      free (state);
      free (module_bytes);
      set_error (error_text, error_capacity,
                 status == WASM3_STATUS_RESOURCE_LIMIT
                 ? "WASM worker startup deadline exceeded"
                 : "could not start isolated WASM worker");
      return status;
    }
  payload = (uint8_t *) malloc ((size_t) module_size + 4u);
  if (!payload)
    {
      worker_terminate (state);
      free (state);
      free (module_bytes);
      set_error (error_text, error_capacity, "could not allocate worker initialization frame");
      return WASM3_STATUS_OUT_OF_MEMORY;
    }
  put_u32 (payload, module_size);
  memcpy (payload + 4, module_bytes, module_size);
  free (module_bytes);
  status = worker_request (state, WASM3_WORKER_OP_INITIALIZE, payload,
                           module_size + 4u, NULL, 0,
                           startup_deadline,
                           error_text, error_capacity);
  free (payload);
  if (status != WASM3_STATUS_OK)
    {
      worker_terminate (state);
      free (state);
      return status;
    }
  module->environment = (IM3Environment) state;
  module->abi_version = WASM3_EXTENSION_ABI_VERSION;
  return WASM3_STATUS_OK;
}

void
wasm3_module_free (wasm3_module *module)
{
  wasm3_worker_state *state;
  if (!module)
    return;
  state = (wasm3_worker_state *) module->environment;
  if (state && state->magic == WASM3_WORKER_STATE_MAGIC)
    {
      if (!state->dead)
        {
          (void) worker_request (state, WASM3_WORKER_OP_SHUTDOWN, NULL, 0,
                                 NULL, 0, now_ms () + WASM3_WORKER_STOP_TIMEOUT_MS,
                                 NULL, 0);
          worker_stop (state);
        }
      else
        worker_terminate (state);
      state->magic = 0;
      free (state);
    }
  memset (module, 0, sizeof (*module));
}

static wasm3_status
worker_call (wasm3_module *module, const char *export_name, uint16_t operation,
             const double *input, double *output, uint16_t count,
             char *error_text, size_t error_capacity)
{
  wasm3_worker_state *state;
  size_t name_length;
  uint32_t payload_length;
  uint8_t payload[4 + 255 + 64];
  uint8_t response[64];
  uint32_t response_length;
  wasm3_status status;
  if (!module || !export_name || !input || !output
      || !module->environment || module->abi_version != WASM3_EXTENSION_ABI_VERSION
      || (operation == WASM3_WORKER_OP_ARRAY && (count == 0 || count > 8)))
    {
      set_error (error_text, error_capacity, "invalid isolated WASM call arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  name_length = strlen (export_name);
  if (name_length == 0 || name_length > 255
      || !wasm3_worker_utf8_valid ((const uint8_t *) export_name, name_length))
    {
      set_error (error_text, error_capacity, "WASM export name length is invalid");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  state = (wasm3_worker_state *) module->environment;
  if (state->magic != WASM3_WORKER_STATE_MAGIC || state->dead)
    {
      set_error (error_text, error_capacity, "WASM worker is unusable");
      return WASM3_STATUS_IO_ERROR;
    }
  put_u16 (payload, (uint16_t) name_length);
  memcpy (payload + 2, export_name, name_length);
  if (operation == WASM3_WORKER_OP_SCALAR)
    {
      uint64_t bits;
      memcpy (&bits, input, sizeof (bits));
      put_u64 (payload + 2 + name_length, bits);
      payload_length = (uint32_t) (2 + name_length + 8);
      response_length = 8;
    }
  else
    {
      put_u16 (payload + 2 + name_length, count);
      for (uint16_t i = 0; i < count; ++i)
        {
          uint64_t bits;
          memcpy (&bits, &input[i], sizeof (bits));
          put_u64 (payload + 4 + name_length + 8u * i, bits);
        }
      payload_length = (uint32_t) (4 + name_length + 8u * count);
      response_length = 8u * count;
    }
  status = worker_request (state, operation, payload, payload_length,
                           response, response_length,
                           now_ms () + WASM3_WORKER_CALL_TIMEOUT_MS,
                           error_text, error_capacity);
  if (status != WASM3_STATUS_OK)
    return status;
  if (operation == WASM3_WORKER_OP_SCALAR)
    {
      uint64_t bits = get_u64 (response);
      double value;
      memcpy (&value, &bits, sizeof (value));
      if (!isfinite (value))
        {
          worker_terminate (state);
          set_error (error_text, error_capacity, "WASM worker returned a non-finite scalar");
          return WASM3_STATUS_IO_ERROR;
        }
      *output = value;
    }
  else
    {
      double temporary[8];
      for (uint16_t i = 0; i < count; ++i)
        {
          uint64_t bits = get_u64 (response + 8u * i);
          memcpy (&temporary[i], &bits, sizeof (bits));
          if (!isfinite (temporary[i]))
            {
              worker_terminate (state);
              set_error (error_text, error_capacity, "WASM worker returned a non-finite array value");
              return WASM3_STATUS_IO_ERROR;
            }
        }
      memcpy (output, temporary, sizeof (double) * count);
    }
  return WASM3_STATUS_OK;
}

wasm3_status
wasm3_call_scalar (wasm3_module *module, const char *export_name,
                   double input, double *output,
                   char *error_text, size_t error_capacity)
{
  return worker_call (module, export_name, WASM3_WORKER_OP_SCALAR,
                      &input, output, 1, error_text, error_capacity);
}

wasm3_status
wasm3_call_array (wasm3_module *module, const char *export_name,
                  double *values, uint32_t count,
                  char *error_text, size_t error_capacity)
{
  double results[8];
  wasm3_status status;
  if (!values || count == 0 || count > 8)
    {
      set_error (error_text, error_capacity, "invalid array WASM call arguments");
      return WASM3_STATUS_INVALID_ARGUMENT;
    }
  status = worker_call (module, export_name, WASM3_WORKER_OP_ARRAY,
                        values, results, (uint16_t) count,
                        error_text, error_capacity);
  if (status == WASM3_STATUS_OK)
    memcpy (values, results, sizeof (double) * count);
  return status;
}
