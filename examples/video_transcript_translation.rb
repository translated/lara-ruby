# frozen_string_literal: true

require "lara"

# Video transcript translation example for the Lara Ruby SDK
#
# This example uploads an MP4 video for transcription, polls the job until the
# translated transcript is ready, prints it and saves the subtitles as VTT.

MAX_WAIT_TIME = 60 * 15 # 15 minutes

def main
  # All examples can use environment variables for credentials:
  # export LARA_ACCESS_KEY_ID="your-access-key-id"
  # export LARA_ACCESS_KEY_SECRET="your-access-key-secret"

  access_key_id = ENV["LARA_ACCESS_KEY_ID"] || "your-access-key-id"
  access_key_secret = ENV["LARA_ACCESS_KEY_SECRET"] || "your-access-key-secret"

  credentials = Lara::Credentials.new(access_key_id, access_key_secret)
  lara = Lara::Translator.new(credentials: credentials)

  # Replace with your actual video file path
  sample_file_path = "sample_video.mp4" # Create this file with your content
  subtitles_path = "sample_video_translated.vtt"

  unless File.exist?(sample_file_path)
    puts "Please create a sample video file at: #{sample_file_path}"
    puts "Add a short MP4 video with speech to transcribe.\n"
    return
  end

  puts "=== Video Transcript Translation ==="
  translate_video(lara, sample_file_path, subtitles_path)
rescue StandardError => e
  puts "Error translating video transcript: #{e}"
end

def translate_video(lara, file_path, subtitles_path)
  # Upload video
  puts "Step 1: Uploading video..."
  video = lara.video.upload_for_transcription(
    file_path: file_path,
    filename: File.basename(file_path),
    source: "en-US",
    target: "de-DE"
  )
  puts "Video uploaded with ID: #{video.id}"

  # Poll until translation is complete
  puts "\nStep 2: Checking status..."
  wait_until_translated(lara, video.id)

  save_results(lara, video.id, subtitles_path)
end

def save_results(lara, id, subtitles_path)
  # Retrieve translated transcript
  puts "\nStep 3: Retrieving translated transcript..."
  result = lara.video.get_translated_transcript(id)
  puts "📝 Translation: #{result.translation}"
  puts "🔎 Segments: #{result.segments.length}"

  # Download the translated subtitles as VTT
  puts "\nStep 4: Downloading subtitles..."
  File.binwrite(subtitles_path, lara.video.download(id, output_format: "vtt"))
  puts "💾 Subtitles saved to: #{File.basename(subtitles_path)}"
end

def wait_until_translated(lara, id)
  start = Time.now

  loop do
    video = lara.video.status(id)
    puts "Current status: #{video.status}"

    case video.status
    when Lara::Models::AudioStatus::TRANSLATED
      return video
    when Lara::Models::AudioStatus::ERROR
      raise "Translation failed: #{video.error_reason || 'Unknown error'}"
    end
    raise "Translation timed out after #{MAX_WAIT_TIME} seconds" if Time.now - start > MAX_WAIT_TIME

    sleep 2
  end
end

main if __FILE__ == $PROGRAM_NAME
