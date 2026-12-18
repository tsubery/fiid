class ReadingLibrary < Library
  def self.first
    super || create!(title: 'Reading List')
  end
end
